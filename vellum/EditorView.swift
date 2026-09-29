import AppKit
import CoreText

final class EditorView: NSView, NSUserInterfaceValidations {

    // MARK: - State

    private let storage = TextStorage()

    /// Every cursor in the document, sorted and merged. `SelectionSet` owns
    /// those invariants; nothing here re-establishes them by hand.
    private var selections = SelectionSet(.zero)

    /// The cursor the single-cursor accessors, scrolling and Escape all refer to.
    private var primary: Selection { selections.primary }

    var font: NSFont =
        NSFont(name: "Monaco", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
    {
        didSet {
            guard font != oldValue else { return }
            engine.font = font
            layoutDidChange()
        }
    }

    /// Visual width of a `\t`, measured in space-character advances. A tab
    /// renders to the next multiple of this width (elastic tab stops).
    var tabWidthInSpaces: Int = 4 {
        didSet {
            guard tabWidthInSpaces != oldValue else { return }
            engine.tabWidthInSpaces = tabWidthInSpaces
            layoutDidChange()
        }
    }

    /// Map from key chords to editor commands. Mutable so callers can rebind.
    var keyBindings = KeyBindings()

    let horizontalPadding: CGFloat = 5
    let verticalPadding: CGFloat = 0

    var onChange: (() -> Void)?

    // MARK: - Layout

    private lazy var engine = TextLayoutEngine(
        storage: storage,
        font: font,
        wrapWidth: wrapWidth,
        tabWidthInSpaces: tabWidthInSpaces,
        topInset: verticalPadding,
        bottomInset: verticalPadding
    )

    private var wrapWidth: CGFloat { max(1, bounds.width - 2 * horizontalPadding) }

    private func layoutDidChange() {
        invalidateIntrinsicContentSize()
        syncFrameHeight()
        needsDisplay = true
    }

    private func syncFrameHeight() {
        let target = targetFrameHeight
        if abs(frame.height - target) > 0.5 {
            super.setFrameSize(NSSize(width: frame.width, height: target))
        }
    }

    private var targetFrameHeight: CGFloat {
        let needed = engine.totalHeight
        let minHeight = enclosingScrollView?.contentSize.height ?? 0
        return max(needed, minHeight)
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: NSView.noIntrinsicMetric, height: targetFrameHeight)
    }

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setupCaretLayer()
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        typingGroupTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(
            self,
            name: NSView.frameDidChangeNotification,
            object: nil
        )
        if let clip = enclosingScrollView?.contentView {
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollClipFrameChanged(_:)),
                name: NSView.frameDidChangeNotification,
                object: clip
            )
            syncFrameHeight()
        }
    }

    @objc private func scrollClipFrameChanged(_ note: Notification) { syncFrameHeight() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged {
            engine.wrapWidth = wrapWidth
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
        syncFrameHeight()
    }

    // MARK: - Public accessors

    var text: String { storage.string }
    var selectionRange: NSRange { primary.range }
    var hasSelection: Bool { selections.hasRange }
    var caret: Int { primary.head }
    var caretAffinity: Affinity { primary.affinity }
    var textLength: Int { storage.length }

    /// Every cursor's range, sorted.
    var selectionRanges: [NSRange] { selections.ranges }
    var cursorCount: Int { selections.count }

    /// The selected text. Cheaper than slicing `text`, which materialises the
    /// whole document. With several cursors this is what the clipboard gets:
    /// one line per cursor, in document order, which is what lets a copy from N
    /// cursors paste back into N cursors.
    var selectedText: String {
        guard selections.isMultiple else { return storage.substring(primary.range) }
        return selections.all.map { storage.substring($0.range) }.joined(separator: "\n")
    }

    /// Rows the document occupies once soft wrapping is taken into account.
    var visualRowCount: Int { engine.visualLineCount }

    /// True when the document is empty or holds only whitespace. Linear in the
    /// document — see `TextStorage.isWhitespaceOnly`.
    var isWhitespaceOnly: Bool { storage.isWhitespaceOnly }

    // MARK: - Caret

    /// Carets rendered as sublayers so we can fade opacity on the compositor
    /// instead of toggling on/off in `draw(_:)`. Matches TextEdit's smooth
    /// pulse rather than a hard blink.
    ///
    /// One layer per visible cursor, reused across updates. Only the cursors on
    /// screen get one, so a document full of cursors costs a viewport's worth of
    /// layers rather than a document's worth.
    private var caretLayers: [CALayer] = []
    private static let caretAnimationKey = "caretPulse"
    private static let caretFadeDuration: CFTimeInterval = 1.06

    private func setupCaretLayer() {
        caretLayers = [makeCaretLayer()]
    }

    private func makeCaretLayer() -> CALayer {
        let l = CALayer()
        l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        l.isHidden = true
        l.backgroundColor = caretColorForCurrentAppearance()
        layer?.addSublayer(l)
        return l
    }

    private func caretColorForCurrentAppearance() -> CGColor {
        var cg: CGColor = NSColor.textInsertionPointColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = NSColor.textInsertionPointColor.cgColor
        }
        return cg
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let color = caretColorForCurrentAppearance()
        for l in caretLayers { l.backgroundColor = color }
    }

    /// Re-position the caret layers and (re)start their pulse so every caret is
    /// fully visible immediately after motion / typing / focus change.
    ///
    /// A cursor with a selection gets no caret, following TextEdit; with several
    /// cursors that rule applies to each one separately.
    private func updateCaret() {
        let active = window?.isKeyWindow == true && window?.firstResponder === self
        let rects = active ? visibleCaretRects() : []
        guard !rects.isEmpty else {
            for l in caretLayers {
                l.isHidden = true
                l.removeAnimation(forKey: Self.caretAnimationKey)
            }
            return
        }
        while caretLayers.count < rects.count { caretLayers.append(makeCaretLayer()) }
        for (i, l) in caretLayers.enumerated() {
            if i < rects.count {
                l.isHidden = false
                l.frame = rects[i]
            } else {
                l.isHidden = true
                l.removeAnimation(forKey: Self.caretAnimationKey)
            }
        }
        startCaretAnimation(count: rects.count)
    }

    /// Caret rectangles for the cursors on screen, in document order.
    private func visibleCaretRects() -> [CGRect] {
        guard engine.visualLineCount > 0 else { return [] }
        // A view with no scroll view around it (or one that has not been laid
        // out yet) has an empty visible rect; its own bounds is the viewport.
        let viewport = visibleRect.isEmpty ? bounds : visibleRect
        let rows = engine.visualRange(intersecting: viewport)
        guard !rows.isEmpty else { return [] }
        var rects: [CGRect] = []
        for i in selections.indices(intersecting: charSpan(ofRows: rows)) {
            let cursor = selections.all[i]
            guard cursor.isCaret else { continue }
            guard let rect = caretRect(atCharIndex: cursor.head, affinity: cursor.affinity)
            else { continue }
            rects.append(rect)
        }
        return rects
    }

    /// Restarts the pulse on the first `count` caret layers. They are all given
    /// the same animation with the same start time, so every caret in the
    /// document blinks in phase.
    private func startCaretAnimation(count: Int) {
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        // Long hold-on, brief fade-out, hold-off, fade-in. Mirrors TextEdit's
        // pulse: most of the cycle the caret is fully visible.
        anim.values = [1.0, 1.0, 0.0, 0.0, 1.0]
        anim.keyTimes = [0.0, 0.45, 0.55, 0.95, 1.0]
        anim.timingFunctions = [
            CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        anim.duration = Self.caretFadeDuration
        anim.repeatCount = .infinity
        anim.beginTime = CACurrentMediaTime()
        for l in caretLayers.prefix(count) {
            l.removeAnimation(forKey: Self.caretAnimationKey)
            l.add(anim, forKey: Self.caretAnimationKey)
        }
    }

    private func resetBlink() { updateCaret() }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Paint every row of `dirtyRect`, including rows outside the viewport.
        // AppKit renders rows nobody is looking at yet — the region a scroll is
        // heading into, and whatever `cacheDisplay` asks for — then keeps the
        // result. Skipping them leaves blank bands that come back only when
        // something else invalidates the view.
        //
        // Still bounded by the viewport, not the document: the work below is
        // proportional to the rows in `dirtyRect`, and AppKit hands an onscreen
        // view a dirty rect no bigger than its backing store. Marking the whole
        // view dirty on a document 475,000pt tall asks for one viewport.
        let rows = engine.visualRange(intersecting: dirtyRect)
        guard !rows.isEmpty else { return }

        if !searchMatches.isEmpty {
            for i in visibleMatchIndices(rows: rows) {
                let color: NSColor =
                    (i == currentMatchIndex)
                    ? NSColor.systemOrange.withAlphaComponent(0.55)
                    : NSColor.systemYellow.withAlphaComponent(0.35)
                color.setFill()
                for rect in rowRects(for: searchMatches[i], rows: rows) { rect.fill() }
            }
        }

        if selections.hasRange {
            let selColor: NSColor =
                (window?.isKeyWindow ?? false)
                ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
            selColor.setFill()
            // Only the cursors that reach these rows, found by binary search, so
            // the fill stays proportional to the rect being painted rather than
            // to the number of cursors in the document.
            for i in selections.indices(intersecting: charSpan(ofRows: rows)) {
                for rect in rowRects(for: selections.all[i].range, rows: rows) { rect.fill() }
            }
        }

        ctx.saveGState()
        ctx.textMatrix = .identity
        for v in rows {
            let row = engine.visualLine(at: v)
            ctx.saveGState()
            ctx.translateBy(x: horizontalPadding, y: row.baselineY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(engine.ctLine(at: v), ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        updateCaret()
    }

    var caretRect: CGRect? {
        caretRect(atCharIndex: primary.head, affinity: primary.affinity)
    }

    /// The document offsets `rows` covers.
    private func charSpan(ofRows rows: Range<Int>) -> NSRange {
        guard !rows.isEmpty else { return NSRange(location: 0, length: 0) }
        let first = engine.visualLine(at: rows.lowerBound)
        let last = engine.visualLine(at: rows.upperBound - 1)
        let lo = first.range.location
        let hi = last.range.location + last.range.length
        return NSRange(location: lo, length: hi - lo)
    }

    func caretRect(atCharIndex index: Int, affinity: Affinity = .downstream) -> CGRect? {
        guard engine.visualLineCount > 0 else { return nil }
        let v = engine.visualIndex(forCharIndex: index, affinity: affinity)
        let row = engine.visualLine(at: v)
        let contentEnd = row.contentRange.location + row.contentRange.length
        let x: CGFloat
        if affinity == .upstream && index == contentEnd {
            x = engine.width(ofRow: row)
        } else {
            x = engine.xOffset(ofCharIndex: index, inRow: row)
        }
        return CGRect(x: horizontalPadding + x, y: row.topY, width: 2, height: row.height)
    }

    /// Fill rectangles for `range`, restricted to the rows being painted.
    func rowRects(for range: NSRange, rows: Range<Int>) -> [CGRect] {
        guard range.length > 0 else { return [] }
        let start = range.location
        let end = range.location + range.length
        var rects: [CGRect] = []
        for v in rows {
            let row = engine.visualLine(at: v)
            let rowStart = row.range.location
            let rowEnd = row.range.location + row.range.length
            let contentEnd = row.contentRange.location + row.contentRange.length
            if rowEnd <= start || rowStart > end { continue }
            if row.range.length == 0 && rowStart == end { continue }
            let x1 = engine.xOffset(ofCharIndex: max(start, rowStart), inRow: row)
            var x2 = engine.xOffset(ofCharIndex: min(end, rowEnd), inRow: row)
            if end > contentEnd {
                // The selection runs past the row's glyphs, so it takes in either a line
                // break or a soft wrap. Match TextEdit and fill to the right edge of the
                // text container rather than hugging the text. An empty line in the middle
                // of a selection has no glyphs at all, and this is the only thing that
                // draws it.
                x2 = max(x2, bounds.width - 2 * horizontalPadding)
            }
            if x2 <= x1 { continue }
            // Snap to the backing pixel grid so vertically adjacent rects share an exact
            // edge. Otherwise fractional line heights leave anti-aliased seams (faint white
            // strips) between lines of a multi-line selection.
            let rect = CGRect(
                x: horizontalPadding + x1,
                y: row.topY,
                width: x2 - x1,
                height: row.height
            )
            rects.append(backingAlignedRect(rect, options: .alignAllEdgesNearest))
        }
        return rects
    }

    /// Indices into `searchMatches` that could show up on the given rows. The
    /// list is sorted, so this is a binary search rather than a filter — the
    /// difference between painting a screenful and walking a million matches.
    private func visibleMatchIndices(rows: Range<Int>) -> Range<Int> {
        guard !searchMatches.isEmpty, !rows.isEmpty else { return 0..<0 }
        let span = charSpan(ofRows: rows)
        let lo = span.location
        let hi = span.location + span.length

        var a = 0
        var b = searchMatches.count
        while a < b {
            let mid = (a + b) / 2
            if searchMatches[mid].location + searchMatches[mid].length <= lo {
                a = mid + 1
            } else {
                b = mid
            }
        }
        var end = a
        while end < searchMatches.count && searchMatches[end].location < hi { end += 1 }
        return a..<end
    }

    // MARK: - Editing (with coalesced undo)

    /// One replacement. A multi-cursor command produces one of these per cursor
    /// and hands the lot to `replaceCharacters(in:primary:coalescable:)`.
    struct TextEdit {
        let range: NSRange
        let replacement: String

        /// An edit that changes nothing. Cursors that have nothing to do — a
        /// backspace at offset zero — contribute one of these, which is what
        /// keeps them alive through the batch and correctly placed afterwards.
        var isNoOp: Bool { range.length == 0 && replacement.isEmpty }
    }

    func replaceCharacters(in range: NSRange, with replacement: String, coalescable: Bool = false) {
        replaceCharacters(
            in: [TextEdit(range: range, replacement: replacement)],
            coalescable: coalescable
        )
    }

    /// The single entry point for changing the text.
    ///
    /// Edits may arrive in any order and may overlap: two cursors on one line
    /// both deleting back to its start produce ranges that nest. They are sorted
    /// and unioned here, then applied back to front, so no edit ever runs against
    /// offsets a previous one has already moved.
    ///
    /// The whole batch is one undo step. It registers a single inverse operation
    /// covering every edit, hands the layout engine one line range per edit,
    /// keeps the search index in step, and fires `onChange` once at the end.
    /// Afterwards each cursor is a caret just past what its own edit inserted.
    func replaceCharacters(in edits: [TextEdit], primary: Int = 0, coalescable: Bool = false) {
        let (normalized, primaryEdit) = Self.merged(
            edits.map { TextEdit(range: clampedRange($0.range), replacement: $0.replacement) },
            primary: primary
        )
        // Nothing to do at all. Bailing keeps a keystroke that changes nothing
        // from pushing an empty step onto the undo stack.
        guard normalized.contains(where: { !$0.isNoOp }) else { return }

        if !coalescable { endTypingGroup() }

        // Everything the undo needs, in one pass. `inverted` is in the
        // coordinates the document will have once the batch has been applied;
        // `restored` is where the replaced text sits once the undo has run,
        // which is simply where it is now.
        var inverted: [TextEdit] = []
        var restored: [NSRange] = []
        var carets: [Selection] = []
        var removedAnything = false
        var insertedAnything = false
        var shift = 0
        for edit in normalized {
            let removed = storage.substring(edit.range)
            let insertedLength = edit.replacement.utf16.count
            removedAnything = removedAnything || !removed.isEmpty
            insertedAnything = insertedAnything || insertedLength > 0
            inverted.append(
                TextEdit(
                    range: NSRange(location: edit.range.location + shift, length: insertedLength),
                    replacement: removed
                )
            )
            restored.append(edit.range)
            carets.append(.caret(at: edit.range.location + shift + insertedLength))
            shift += insertedLength - edit.range.length
        }

        if let undo = undoManager {
            // The editor owns undo grouping: multi-edit commands open their own
            // group, and any other edit gets one group per call here. Without
            // this, registration relies on the window undo manager's per-event
            // grouping — and throws under the tests' groupsByEvent = false
            // manager, where no group is ever opened implicitly.
            let opensGroup = undo.groupingLevel == 0
            if opensGroup { undo.beginUndoGrouping() }
            defer { if opensGroup { undo.endUndoGrouping() } }
            undo.registerUndo(withTarget: self) { target in
                target.replaceCharacters(in: inverted, primary: primaryEdit)
                target.selectRestored(restored, primary: primaryEdit)
            }
            if !removedAnything {
                undo.setActionName("Typing")
            } else if !insertedAnything {
                undo.setActionName("Delete")
            } else {
                undo.setActionName("Replace")
            }
        }

        for edit in normalized.reversed() {
            let result = storage.replace(edit.range, with: edit.replacement)
            engine.applyEdit(result)
            updateSearchMatches(
                replacing: edit.range,
                withLength: edit.replacement.utf16.count
            )
        }

        selections = SelectionSet(carets, primary: primaryEdit)
        layoutDidChange()
        resetBlink()
        scrollCaretIntoView()
        onChange?()
    }

    /// Sorts edits by position and unions any that overlap, concatenating their
    /// replacements. Returns where the primary cursor's edit ended up.
    private static func merged(
        _ edits: [TextEdit],
        primary: Int
    ) -> ([TextEdit], Int) {
        guard edits.count > 1 else { return (edits, 0) }
        let primary = max(0, min(edits.count - 1, primary))
        var order = Array(edits.indices)
        order.sort { a, b in
            let x = edits[a].range
            let y = edits[b].range
            if x.location != y.location { return x.location < y.location }
            if x.length != y.length { return x.length < y.length }
            return a < b
        }

        var result: [TextEdit] = []
        var primaryOut = 0
        var i = 0
        while i < order.count {
            let location = edits[order[i]].range.location
            var end = location + edits[order[i]].range.length
            var replacement = edits[order[i]].replacement
            var groupHasPrimary = order[i] == primary
            var j = i + 1
            while j < order.count && edits[order[j]].range.location < end {
                let next = edits[order[j]]
                end = max(end, next.range.location + next.range.length)
                replacement += next.replacement
                if order[j] == primary { groupHasPrimary = true }
                j += 1
            }
            if groupHasPrimary { primaryOut = result.count }
            result.append(
                TextEdit(
                    range: NSRange(location: location, length: end - location),
                    replacement: replacement
                )
            )
            i = j
        }
        return (result, primaryOut)
    }

    /// Highlights what an undo or redo just put back, which is where TextEdit
    /// leaves the selection. An operation that only removed text restores
    /// nothing, so that cursor collapses to a caret at the removal point. A
    /// multi-cursor edit restores every one of its cursors.
    private func selectRestored(_ ranges: [NSRange], primary: Int) {
        selections = SelectionSet(
            ranges.map {
                Selection(
                    anchor: $0.location,
                    head: $0.location + $0.length,
                    affinity: .downstream,
                    preferredX: nil
                )
            },
            primary: primary
        )
        .clamped(to: textLength)
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func clampedRange(_ range: NSRange) -> NSRange {
        let lo = max(0, min(storage.length, range.location))
        let hi = max(lo, min(storage.length, range.location + range.length))
        return NSRange(location: lo, length: hi - lo)
    }

    /// Runs one edit per cursor as a single undo step. Cursors with nothing to do
    /// return a no-op edit rather than dropping out, so they survive the batch.
    private func editEachCursor(coalescable: Bool = false, _ editFor: (Selection) -> TextEdit) {
        replaceCharacters(
            in: selections.all.map(editFor),
            primary: selections.primaryIndex,
            coalescable: coalescable
        )
    }

    private func insertText(_ str: String) {
        // Only a lone printable character typed at bare carets coalesces into
        // the running undo group, exactly as with one cursor.
        let isSingleChar =
            !selections.hasRange && str.utf16.count == 1
            && str.unicodeScalars.first.map { $0.value >= 0x20 && $0.value != 0x09 } == true
        if isSingleChar { extendTypingGroup() }
        editEachCursor(coalescable: isSingleChar) {
            TextEdit(range: $0.range, replacement: str)
        }
    }

    /// ⌘↩. TextEdit has no such command, so this follows VSCode: each cursor
    /// gets a newline at the end of the logical line its head is on and becomes
    /// a caret on the new empty line, dropping any selection.
    private func insertLineBelow() {
        editEachCursor { cursor in
            let line = storage.lineIndex(containing: cursor.head)
            let r = storage.lineRange(line)
            let end = r.location + r.length - terminatorLength(ofLine: line)
            return TextEdit(range: NSRange(location: end, length: 0), replacement: "\n")
        }
    }

    private func deleteBackward() {
        endTypingGroup()
        editEachCursor { cursor in
            guard cursor.isCaret else { return TextEdit(range: cursor.range, replacement: "") }
            guard cursor.head > 0 else { return Self.noOp(at: cursor.head) }
            var start = cursor.head - 1
            let c = storage.character(at: start)
            if (0xDC00...0xDFFF).contains(c) && start > 0 { start -= 1 }
            return TextEdit(
                range: NSRange(location: start, length: cursor.head - start),
                replacement: ""
            )
        }
    }

    private func deleteForward() {
        endTypingGroup()
        editEachCursor { cursor in
            guard cursor.isCaret else { return TextEdit(range: cursor.range, replacement: "") }
            guard cursor.head < storage.length else { return Self.noOp(at: cursor.head) }
            var len = 1
            let c = storage.character(at: cursor.head)
            if (0xD800...0xDBFF).contains(c) && cursor.head + 1 < storage.length { len = 2 }
            return TextEdit(
                range: NSRange(location: cursor.head, length: len),
                replacement: ""
            )
        }
    }

    private func deleteByWord(_ direction: Int) {
        endTypingGroup()
        editEachCursor { cursor in
            guard cursor.isCaret else { return TextEdit(range: cursor.range, replacement: "") }
            let range = deleteWordRange(in: storage, from: cursor.head, direction: direction)
            return TextEdit(range: range, replacement: "")
        }
    }

    /// ⌘⌫. Clears the line back to its start, and on a line that is already
    /// empty joins it to the line above instead.
    ///
    /// `isRepeat` is the key's autorepeat flag, and it gates only the join.
    /// Holding the key on a line with text should empty that line and stop
    /// there; without the gate the same held press would go on to eat the
    /// lines above it.
    private func deleteToLineStart(isRepeat: Bool) {
        endTypingGroup()
        editEachCursor { cursor in
            guard cursor.isCaret else { return TextEdit(range: cursor.range, replacement: "") }
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let rowStart = engine.visualLine(at: v).range.location
            if rowStart < cursor.head {
                return TextEdit(
                    range: NSRange(location: rowStart, length: cursor.head - rowStart),
                    replacement: ""
                )
            }
            guard !isRepeat, cursor.head > 0, isOnAnEmptyLine(cursor.head) else {
                return Self.noOp(at: cursor.head)
            }
            var start = cursor.head - 1
            let c = storage.character(at: start)
            if (0xDC00...0xDFFF).contains(c) && start > 0 { start -= 1 }
            return TextEdit(
                range: NSRange(location: start, length: cursor.head - start),
                replacement: ""
            )
        }
    }

    private static func noOp(at position: Int) -> TextEdit {
        TextEdit(range: NSRange(location: position, length: 0), replacement: "")
    }

    /// True when the logical line holding `position` has nothing but a terminator.
    private func isOnAnEmptyLine(_ position: Int) -> Bool {
        let line = storage.lineIndex(containing: position)
        return storage.lineRange(line).length == terminatorLength(ofLine: line)
    }

    /// Length of the terminator ending logical line `line`: 0 on the last line,
    /// 2 for CRLF, 1 otherwise.
    private func terminatorLength(ofLine line: Int) -> Int {
        let r = storage.lineRange(line)
        guard r.length > 0 else { return 0 }
        let last = storage.character(at: r.location + r.length - 1)
        guard last == 0x0A || last == 0x0D else { return 0 }
        let crlf =
            last == 0x0A && r.length > 1
            && storage.character(at: r.location + r.length - 2) == 0x0D
        return crlf ? 2 : 1
    }

    // MARK: - Typing coalescing

    private var typingGroupActive = false
    private var typingGroupTimer: Timer?
    private let typingGroupIdleTimeout: TimeInterval = 0.5

    /// Keeps the current run of typing inside one undo group, so a burst of
    /// keystrokes undoes as a unit. Each call restarts an idle timer; pausing
    /// longer than `typingGroupIdleTimeout` closes the group.
    private func extendTypingGroup() {
        if !typingGroupActive {
            undoManager?.beginUndoGrouping()
            typingGroupActive = true
        }
        typingGroupTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: typingGroupIdleTimeout, repeats: false) {
            [weak self] _ in self?.endTypingGroup()
        }
        RunLoop.current.add(t, forMode: .common)
        typingGroupTimer = t
    }

    /// Closes the open typing group, if any. Everything that isn't plain typing
    /// — delete, paste, caret moves, find/replace, indent — calls this first so
    /// it lands in its own undo step.
    private func endTypingGroup() {
        guard typingGroupActive else { return }
        typingGroupTimer?.invalidate()
        typingGroupTimer = nil
        undoManager?.endUndoGrouping()
        typingGroupActive = false
    }

    // MARK: - Caret movement

    /// Collapses to one cursor at `range`. Setting the selection outright — a
    /// click, Select All, a find hit — is how the editor gets back to a single
    /// cursor.
    func setSelection(_ range: NSRange, affinity: Affinity = .downstream) {
        endTypingGroup()
        let n = textLength
        selections = SelectionSet(
            Selection(
                anchor: max(0, min(n, range.location)),
                head: max(0, min(n, range.location + range.length)),
                affinity: affinity,
                preferredX: nil
            )
        )
        afterSelectionChange()
    }

    /// Replaces every cursor. Ranges may arrive in any order and may overlap;
    /// they come back sorted and merged.
    func setSelections(_ ranges: [NSRange], primary: Int = 0) {
        endTypingGroup()
        selections = SelectionSet(
            ranges.map {
                Selection(
                    anchor: $0.location,
                    head: $0.location + $0.length,
                    affinity: .downstream,
                    preferredX: nil
                )
            },
            primary: primary
        )
        .clamped(to: textLength)
        afterSelectionChange()
    }

    /// Collapses to one cursor. When `extending`, it keeps the primary cursor's
    /// anchor and drops the secondaries, the way a shift-click does.
    func setCaret(_ position: Int, extending: Bool = false, affinity: Affinity = .downstream) {
        endTypingGroup()
        selections = SelectionSet(
            placingCaret(primary, at: position, extending: extending, affinity: affinity)
        )
        afterSelectionChange()
    }

    /// Runs a motion on every cursor at once. Cursors that run into each other
    /// merge, which is what `SelectionSet` does on the way back in.
    private func moveCursors(_ transform: (Selection) -> Selection) {
        endTypingGroup()
        selections = selections.mapped(transform)
        afterSelectionChange()
    }

    private func afterSelectionChange() {
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func placingCaret(
        _ cursor: Selection,
        at position: Int,
        extending: Bool,
        affinity: Affinity = .downstream
    ) -> Selection {
        var out = cursor
        let p = max(0, min(textLength, position))
        if extending {
            out.head = p
        } else {
            out.anchor = p
            out.head = p
        }
        out.affinity = affinity
        out.preferredX = nil
        return out
    }

    private func moveHorizontal(_ delta: Int, extending: Bool) {
        moveCursors { cursor in
            if !cursor.isCaret && !extending {
                return placingCaret(
                    cursor,
                    at: delta > 0 ? cursor.high : cursor.low,
                    extending: false
                )
            }
            // A soft-wrap boundary is two visual caret positions at one offset:
            // the end of the wrapped line (upstream) and the start of the next
            // (downstream). Arrowing across the boundary visits both — the caret
            // flips between them before it crosses a character — so left/right
            // sequences are exact inverses. Shift-extension skips the flip: every
            // press should change the selection.
            if !extending && engine.isSoftWrapBoundary(cursor.head) {
                if delta < 0 && cursor.affinity == .downstream {
                    return placingCaret(
                        cursor,
                        at: cursor.head,
                        extending: false,
                        affinity: .upstream
                    )
                }
                if delta > 0 && cursor.affinity == .upstream {
                    return placingCaret(cursor, at: cursor.head, extending: false)
                }
            }
            var pos = cursor.head + delta
            if pos > 0 && pos < storage.length {
                let c = storage.character(at: pos)
                if (0xDC00...0xDFFF).contains(c) { pos += (delta > 0 ? 1 : -1) }
            }
            // Arriving at the boundary stops at the near visual position first:
            // moving right, the end of the wrapped line; moving left, the start
            // of the next (the downstream default).
            let affinity: Affinity =
                (delta > 0 && engine.isSoftWrapBoundary(pos)) ? .upstream : .downstream
            return placingCaret(cursor, at: pos, extending: extending, affinity: affinity)
        }
    }

    private func moveHorizontalByWord(_ delta: Int, extending: Bool) {
        moveCursors { cursor in
            if !cursor.isCaret && !extending {
                return placingCaret(
                    cursor,
                    at: delta > 0 ? cursor.high : cursor.low,
                    extending: false
                )
            }
            let pos = wordBoundary(
                in: storage,
                from: cursor.head,
                direction: delta,
                multicursor: selections.count > 1
            )
            return placingCaret(cursor, at: pos, extending: extending)
        }
    }

    private func moveVertical(_ delta: Int, extending: Bool) {
        moveToRow(offsetBy: delta, extending: extending)
    }

    private func movePage(_ delta: Int, extending: Bool) {
        let visibleHeight = enclosingScrollView?.contentView.bounds.height ?? bounds.height
        let pageRows = max(1, Int(visibleHeight / max(1, engine.lineHeight)))
        moveToRow(offsetBy: delta * pageRows, extending: extending)
    }

    /// Moves every cursor `rowDelta` visual rows, keeping its column. Shared by
    /// the arrow keys and Page Up/Down, which differ only in how far they jump.
    private func moveToRow(offsetBy rowDelta: Int, extending: Bool) {
        let rowCount = engine.visualLineCount
        guard rowCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let currentX = columnX(of: cursor, inRow: v)
            let targetIndex = v + rowDelta
            var newPos: Int
            var newAffinity: Affinity = .downstream
            if targetIndex < 0 {
                newPos = 0
            } else if targetIndex >= rowCount {
                newPos = textLength
            } else {
                (newPos, newAffinity) = position(atX: currentX, inRow: targetIndex)
            }

            var out = cursor
            if extending {
                out.head = newPos
            } else {
                out.anchor = newPos
                out.head = newPos
            }
            out.affinity = newAffinity
            out.preferredX = currentX
            return out
        }
    }

    /// The column a cursor is in, in points: the one it has remembered across
    /// vertical motion if it has one, else where it actually sits.
    private func columnX(of cursor: Selection, inRow v: Int) -> CGFloat {
        if let px = cursor.preferredX { return px }
        let row = engine.visualLine(at: v)
        let contentEnd = row.contentRange.location + row.contentRange.length
        if cursor.affinity == .upstream && cursor.head == contentEnd {
            return engine.width(ofRow: row)
        }
        return engine.xOffset(ofCharIndex: cursor.head, inRow: row)
    }

    /// Where column `x` lands on a row. A row too short to reach it clamps to
    /// its end; the caller keeps `x` as the remembered column regardless.
    private func position(atX x: CGFloat, inRow index: Int) -> (Int, Affinity) {
        let row = engine.visualLine(at: index)
        let pos = engine.charIndex(atX: x, inRow: row)
        let contentEnd = row.contentRange.location + row.contentRange.length
        return (pos, (row.endsInSoftWrap && pos == contentEnd) ? .upstream : .downstream)
    }

    private func moveToVisualLineStart(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            return placingCaret(
                cursor,
                at: engine.visualLine(at: v).range.location,
                extending: extending
            )
        }
    }

    private func moveToVisualLineEnd(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let row = engine.visualLine(at: v)
            let contentEnd = row.contentRange.location + row.contentRange.length
            return placingCaret(
                cursor,
                at: contentEnd,
                extending: extending,
                affinity: row.endsInSoftWrap ? .upstream : .downstream
            )
        }
    }

    private func moveToDocumentStart(extending: Bool) {
        moveCursors { placingCaret($0, at: 0, extending: extending) }
    }

    private func moveToDocumentEnd(extending: Bool) {
        moveCursors { placingCaret($0, at: textLength, extending: extending) }
    }

    private func scrollCaretIntoView() {
        guard let rect = caretRect else { return }
        scrollToVisible(rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding))
    }

    // MARK: - Multiple cursors

    /// ⌥⇧↑ / ⌥⇧↓. VSCode's Add Cursor Above/Below: every existing cursor spawns
    /// a copy on the adjacent row, and the copies that land where a cursor
    /// already is merge away. Holding the key therefore grows the block by one
    /// row a press from whichever end is moving.
    ///
    /// The copy inherits the source cursor's remembered column, so a run of rows
    /// too short to reach it does not drag the column left — the cursors past
    /// them line up again.
    private func addCursors(rowDelta: Int) {
        endTypingGroup()
        guard engine.visualLineCount > 0 else { return }
        let added = selections.all.compactMap { cursorOnAdjacentRow($0, rowDelta: rowDelta) }
        guard !added.isEmpty else { return }
        selections = selections.adding(added)
        resetBlink()
        // Follow the cursor that just appeared furthest out, not the primary:
        // the new one is what the user is watching for.
        if let outermost = rowDelta > 0 ? selections.all.last : selections.all.first {
            scrollCursorIntoView(outermost)
        }
        needsDisplay = true
    }

    /// A copy of `cursor` one row away, or nil when there is no such row. A
    /// cursor with a selection carries the whole selection across, VSCode-style.
    private func cursorOnAdjacentRow(_ cursor: Selection, rowDelta: Int) -> Selection? {
        let rowCount = engine.visualLineCount
        let sourceRow = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
        let targetRow = sourceRow + rowDelta
        guard targetRow >= 0, targetRow < rowCount else { return nil }
        let x = columnX(of: cursor, inRow: sourceRow)
        let (headPos, headAffinity) = position(atX: x, inRow: targetRow)

        var out = cursor
        out.head = headPos
        out.affinity = headAffinity
        out.preferredX = x
        if cursor.isCaret {
            out.anchor = headPos
            return out
        }
        // The anchor has no remembered column of its own, so it re-measures from
        // where it sits. Only the head's column is carried across rows.
        let anchorSourceRow = engine.visualIndex(forCharIndex: cursor.anchor)
        let anchorTargetRow = anchorSourceRow + rowDelta
        guard anchorTargetRow >= 0, anchorTargetRow < rowCount else { return nil }
        let anchorX = engine.xOffset(
            ofCharIndex: cursor.anchor,
            inRow: engine.visualLine(at: anchorSourceRow)
        )
        out.anchor = position(atX: anchorX, inRow: anchorTargetRow).0
        return out
    }

    /// Escape. VSCode keeps the cursor the user started from.
    private func collapseCursors() {
        guard selections.isMultiple else { return }
        endTypingGroup()
        selections = selections.collapsedToPrimary()
        afterSelectionChange()
    }

    private func scrollCursorIntoView(_ cursor: Selection) {
        guard let rect = caretRect(atCharIndex: cursor.head, affinity: cursor.affinity) else {
            return
        }
        scrollToVisible(rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding))
    }

    // MARK: - Indent / outdent

    /// Every logical line any cursor touches, sorted, each listed once. Cursors
    /// are already sorted and disjoint, so this is a single pass.
    ///
    /// A selection that ends exactly at a line start (shift-down selects whole
    /// lines that way) counts that line only when `countingLineStartedAtHigh`.
    private func touchedLines(countingLineStartedAtHigh: Bool = true) -> [Int] {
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

    /// Splits sorted line numbers into runs of consecutive lines. Each run is
    /// rewritten as one edit; cursors far apart in the document produce separate
    /// runs rather than one edit spanning everything between them.
    private static func lineGroups(_ lines: [Int]) -> [Range<Int>] {
        var groups: [Range<Int>] = []
        var i = 0
        while i < lines.count {
            var j = i + 1
            while j < lines.count && lines[j] == lines[j - 1] + 1 { j += 1 }
            groups.append(lines[i]..<(lines[j - 1] + 1))
            i = j
        }
        return groups
    }

    private func spanRange(ofLines lines: Range<Int>) -> NSRange {
        let start = storage.lineStarts[lines.lowerBound]
        let last = storage.lineRange(lines.upperBound - 1)
        return NSRange(location: start, length: last.location + last.length - start)
    }

    /// Adds one level of indentation to every logical line a cursor touches,
    /// including a bare caret's own line.
    private func indentSelection() {
        // A caret at column 0 rides the tab that gets inserted in front of it. A
        // selection instead keeps its start, so the new indentation ends up inside
        // the selection and repeated indents stay reversible.
        let caretRidesIndent = !hasSelection
        var lineStarts: [Int] = []
        var edits: [TextEdit] = []
        for group in Self.lineGroups(touchedLines()) {
            var rewritten = ""
            for line in group {
                let r = storage.lineRange(line)
                lineStarts.append(r.location)
                rewritten += "\t"
                rewritten += storage.substring(r)
            }
            edits.append(TextEdit(range: spanRange(ofLines: group), replacement: rewritten))
        }

        applySpanRewrite(edits, actionName: "Indent") { position in
            var shift = 0
            for start in lineStarts where caretRidesIndent ? start <= position : start < position {
                shift += 1
            }
            return position + shift
        }
    }

    private func outdentSelection() {
        var removals: [(start: Int, length: Int)] = []
        for line in touchedLines() {
            let r = storage.lineRange(line)
            guard r.length > 0 else { continue }
            let c = storage.character(at: r.location)
            var length = 0
            if c == 0x09 {
                length = 1
            } else if c == 0x20 {
                while length < 4 && length < r.length
                    && storage.character(at: r.location + length) == 0x20
                {
                    length += 1
                }
            }
            if length > 0 { removals.append((r.location, length)) }
        }
        guard !removals.isEmpty else { return }

        var edits: [TextEdit] = []
        for group in Self.lineGroups(touchedLines()) {
            var rewritten = ""
            var changed = false
            for line in group {
                let r = storage.lineRange(line)
                let drop = removals.first { $0.start == r.location }?.length ?? 0
                changed = changed || drop > 0
                rewritten += storage.substring(
                    NSRange(location: r.location + drop, length: r.length - drop)
                )
            }
            guard changed else { continue }
            edits.append(TextEdit(range: spanRange(ofLines: group), replacement: rewritten))
        }

        applySpanRewrite(edits, actionName: "Outdent") { position in
            var shift = 0
            for removal in removals where removal.start < position {
                shift += min(removal.length, position - removal.start)
            }
            return max(0, position - shift)
        }
    }

    /// ⌘D. Deletes every logical line a cursor touches, terminator included,
    /// as one undo step. TextEdit has no such command, so this follows VSCode:
    /// a run that reaches the last line takes the terminator above it too,
    /// so the document does not end up with a blank line it never had, and
    /// each cursor becomes a caret on the line that slid into the gap (the
    /// line above, for a run at the end), keeping its column where it fits.
    private func deleteLines() {
        let before = selections
        let lineCount = storage.lineCount
        var edits: [TextEdit] = []
        // Where each deleted run's cursors end up, in post-edit coordinates.
        struct Landing {
            let lines: Range<Int>
            let start: Int
            let contentLength: Int
        }
        var landings: [Landing] = []
        var deletedSoFar = 0
        for group in Self.lineGroups(touchedLines(countingLineStartedAtHigh: false)) {
            var range = spanRange(ofLines: group)
            var start = 0
            var contentLength = 0
            if group.upperBound < lineCount {
                start = range.location - deletedSoFar
                contentLength =
                    storage.lineRange(group.upperBound).length
                    - terminatorLength(ofLine: group.upperBound)
            } else if group.lowerBound > 0 {
                let above = group.lowerBound - 1
                let terminator = terminatorLength(ofLine: above)
                range = NSRange(
                    location: range.location - terminator,
                    length: range.length + terminator
                )
                start = storage.lineStarts[above] - deletedSoFar
                contentLength = storage.lineRange(above).length - terminator
            }
            landings.append(Landing(lines: group, start: start, contentLength: contentLength))
            deletedSoFar += range.length
            edits.append(TextEdit(range: range, replacement: ""))
        }
        // Only an empty document deletes nothing; don't push an empty undo step.
        guard deletedSoFar > 0 else { return }

        // Cursors are sorted and never overlap, so the lines their `low` ends
        // sit on are sorted too, and one pass over the runs finds each cursor's
        // landing. The column comes from the head, which for a selection ending
        // at a line start is column zero of the line that slides into the gap.
        var targets: [Int] = []
        var landing = 0
        for cursor in before.all {
            let lowLine = storage.lineIndex(containing: cursor.low)
            while !landings[landing].lines.contains(lowLine) { landing += 1 }
            let column =
                cursor.head - storage.lineStarts[storage.lineIndex(containing: cursor.head)]
            targets.append(landings[landing].start + min(column, landings[landing].contentLength))
        }

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        replaceCharacters(in: edits)
        undoManager?.setActionName("Delete Line")
        undoManager?.endUndoGrouping()

        selections = SelectionSet(
            targets.map { Selection.caret(at: $0) },
            primary: before.primaryIndex
        )
        needsDisplay = true
    }

    /// Rewrites runs of whole logical lines and maps every cursor through the
    /// result. Rewriting a run in one edit rather than one edit per line keeps
    /// indenting a large selection proportional to the selection instead of to
    /// the selection times the document, and keeps it to one undo step.
    private func applySpanRewrite(
        _ edits: [TextEdit],
        actionName: String,
        mapPosition: (Int) -> Int
    ) {
        guard !edits.isEmpty else { return }
        let before = selections

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        replaceCharacters(in: edits)
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()

        selections = before.mapped { cursor in
            var out = cursor
            out.anchor = max(0, min(textLength, mapPosition(cursor.anchor)))
            out.head = max(0, min(textLength, mapPosition(cursor.head)))
            out.affinity = .downstream
            out.preferredX = nil
            return out
        }
        needsDisplay = true
    }

    // MARK: - Search

    private(set) var searchQuery: String = ""
    private(set) var searchMatches: [NSRange] = []
    private(set) var currentMatchIndex: Int?
    var onSearchUpdate: (() -> Void)?

    func setSearch(query: String) {
        // Typing another character into the find field is the common case, and
        // over an ASCII document the longer query can only match where the
        // shorter one already does, so the existing list is refined instead of
        // rescanning the document. Non-ASCII documents rescan: full case
        // folding ("ss" matching "ß") and decomposed accents let the longer
        // query match at offsets the shorter one skipped.
        let extendsCurrentQuery =
            storage.isASCIIOnly
            && !searchQuery.isEmpty && query.utf16.count > searchQuery.utf16.count
            && query.range(of: searchQuery, options: [.caseInsensitive, .anchored]) != nil
        searchQuery = query
        if extendsCurrentQuery {
            searchMatches = refineMatches(searchMatches)
        } else {
            recomputeSearchMatches()
        }
        if let first = searchMatches.firstIndex(where: { $0.location >= caret }) {
            currentMatchIndex = first
        } else if !searchMatches.isEmpty {
            currentMatchIndex = 0
        } else {
            currentMatchIndex = nil
        }
        if let idx = currentMatchIndex { setSelection(searchMatches[idx]) }
        onSearchUpdate?()
        needsDisplay = true
    }

    func clearSearch() {
        searchQuery = ""
        searchMatches = []
        currentMatchIndex = nil
        onSearchUpdate?()
        needsDisplay = true
    }

    func findNext() { stepMatch(+1) }
    func findPrevious() { stepMatch(-1) }

    private func stepMatch(_ delta: Int) {
        guard !searchMatches.isEmpty else { return }
        if let idx = currentMatchIndex {
            currentMatchIndex = (idx + delta + searchMatches.count) % searchMatches.count
        } else {
            currentMatchIndex = delta > 0 ? 0 : searchMatches.count - 1
        }
        if let idx = currentMatchIndex { setSelection(searchMatches[idx]) }
        onSearchUpdate?()
    }

    func replaceCurrentMatch(with replacement: String) {
        guard let idx = currentMatchIndex, idx < searchMatches.count else { return }
        replaceCharacters(in: searchMatches[idx], with: replacement)
        if let next = searchMatches.firstIndex(where: { $0.location >= caret }) {
            currentMatchIndex = next
        } else if !searchMatches.isEmpty {
            currentMatchIndex = 0
        } else {
            currentMatchIndex = nil
        }
        if let idx = currentMatchIndex { setSelection(searchMatches[idx]) }
        onSearchUpdate?()
    }

    func replaceAllMatches(with replacement: String) {
        guard let first = searchMatches.first, let last = searchMatches.last else { return }

        // One replacement over the whole affected span. Replacing match by match
        // would re-run layout and the search index once per match.
        let spanStart = first.location
        let spanEnd = last.location + last.length
        var rewritten = ""
        var cursor = spanStart
        for match in searchMatches {
            rewritten += storage.substring(
                NSRange(location: cursor, length: match.location - cursor)
            )
            rewritten += replacement
            cursor = match.location + match.length
        }
        rewritten += storage.substring(NSRange(location: cursor, length: spanEnd - cursor))

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        replaceCharacters(
            in: NSRange(location: spanStart, length: spanEnd - spanStart),
            with: rewritten
        )
        undoManager?.setActionName("Replace All")
        undoManager?.endUndoGrouping()

        recomputeSearchMatches()
        currentMatchIndex = searchMatches.isEmpty ? nil : 0
        onSearchUpdate?()
    }

    private func recomputeSearchMatches() {
        guard !searchQuery.isEmpty else {
            searchMatches = []
            currentMatchIndex = nil
            return
        }
        searchMatches = findMatches(in: NSRange(location: 0, length: storage.length))
        if let idx = currentMatchIndex, idx >= searchMatches.count {
            currentMatchIndex = searchMatches.isEmpty ? nil : searchMatches.count - 1
        }
    }

    private func findMatches(in range: NSRange) -> [NSRange] {
        guard !searchQuery.isEmpty, range.length > 0 else { return [] }
        let query = searchQuery
        return storage.withNSString { ns in
            var result: [NSRange] = []
            var loc = max(0, range.location)
            let end = min(ns.length, range.location + range.length)
            while loc < end {
                let found = ns.range(
                    of: query,
                    options: [.caseInsensitive],
                    range: NSRange(location: loc, length: end - loc)
                )
                if found.location == NSNotFound { break }
                result.append(found)
                loc = found.location + max(1, found.length)
            }
            return result
        }
    }

    /// Narrows `previous` to the matches of `searchQuery` after it grew by a
    /// suffix, without rescanning the document. Only sound while the document
    /// is pure ASCII — see the eligibility check in `setSearch`.
    ///
    /// Over ASCII, any occurrence of the longer query starts at an occurrence
    /// of the shorter one, and the greedy scan guarantees every occurrence it
    /// skipped still starts inside a listed match — so searching just the
    /// listed matches' spans, left to right with the same skip rule, reproduces
    /// what a full rescan would list. Cost is the match count, not the
    /// document.
    private func refineMatches(_ previous: [NSRange]) -> [NSRange] {
        let query = searchQuery
        // Slack past the query's own length covers case-insensitive matches
        // that come out longer than what was typed.
        let margin = query.utf16.count + 8
        return storage.withNSString { ns in
            var refined: [NSRange] = []
            var cursor = 0
            for old in previous {
                // New matches must start before the old match's end; they may
                // extend past it, hence the margin on the search window.
                let startLimit = old.location + old.length
                var from = max(cursor, old.location)
                while from < startLimit {
                    let windowEnd = min(ns.length, startLimit - 1 + margin)
                    guard windowEnd > from else { break }
                    let found = ns.range(
                        of: query,
                        options: [.caseInsensitive],
                        range: NSRange(location: from, length: windowEnd - from)
                    )
                    guard found.location != NSNotFound, found.location < startLimit else { break }
                    refined.append(found)
                    cursor = found.location + max(1, found.length)
                    from = cursor
                }
            }
            return refined
        }
    }

    /// Brings `searchMatches` up to date after an edit without rescanning the
    /// document. Matches before the edit keep their offsets, matches after it
    /// shift by the length change, and only a window around the edit is
    /// searched again.
    private func updateSearchMatches(replacing oldRange: NSRange, withLength newLength: Int) {
        guard !searchQuery.isEmpty else { return }
        let delta = newLength - oldRange.length

        // A match has to start within this much of the edit to be able to reach
        // it. The slack past the query's own length covers case-insensitive
        // matches that come out longer than what was typed.
        let margin = searchQuery.utf16.count + 8
        let windowStart = max(0, oldRange.location - margin)
        let windowEnd = min(storage.length, oldRange.location + newLength + margin)
        let oldWindowEnd = windowEnd - delta

        var updated: [NSRange] = []
        updated.reserveCapacity(searchMatches.count + 8)

        var i = 0
        while i < searchMatches.count && searchMatches[i].location < windowStart {
            updated.append(searchMatches[i])
            i += 1
        }

        // Start the rescan past anything already kept so the list can never end
        // up with two matches overlapping each other.
        let keptEnd = updated.last.map { $0.location + max(1, $0.length) } ?? 0
        let rescanStart = max(windowStart, keptEnd)
        let rescanEnd = min(storage.length, windowEnd + margin)
        if rescanEnd > rescanStart {
            for match in findMatches(
                in: NSRange(location: rescanStart, length: rescanEnd - rescanStart)
            ) where match.location < windowEnd {
                updated.append(match)
            }
        }

        let boundary = updated.last.map { $0.location + max(1, $0.length) } ?? 0
        while i < searchMatches.count {
            let shifted = searchMatches[i].location + delta
            if searchMatches[i].location >= oldWindowEnd && shifted >= boundary { break }
            i += 1
        }
        while i < searchMatches.count {
            var match = searchMatches[i]
            match.location += delta
            updated.append(match)
            i += 1
        }

        searchMatches = updated
        if let idx = currentMatchIndex, idx >= updated.count {
            currentMatchIndex = updated.isEmpty ? nil : updated.count - 1
        }
        onSearchUpdate?()
    }

    // MARK: - Command dispatch

    /// Runs `command`. `isRepeat` carries the originating key event's autorepeat
    /// flag, which a couple of commands need in order to stop rather than run on
    /// while the key is held.
    func execute(_ command: EditorCommand, isRepeat: Bool = false) {
        switch command {
        case .moveLeft(let ext): moveHorizontal(-1, extending: ext)
        case .moveRight(let ext): moveHorizontal(1, extending: ext)
        case .moveUp(let ext): moveVertical(-1, extending: ext)
        case .moveDown(let ext): moveVertical(1, extending: ext)
        case .moveLeftByWord(let ext): moveHorizontalByWord(-1, extending: ext)
        case .moveRightByWord(let ext): moveHorizontalByWord(1, extending: ext)
        case .moveToLineStart(let ext): moveToVisualLineStart(extending: ext)
        case .moveToLineEnd(let ext): moveToVisualLineEnd(extending: ext)
        case .moveToDocumentStart(let ext): moveToDocumentStart(extending: ext)
        case .moveToDocumentEnd(let ext): moveToDocumentEnd(extending: ext)
        case .movePageUp(let ext): movePage(-1, extending: ext)
        case .movePageDown(let ext): movePage(1, extending: ext)
        case .insertNewline: insertText("\n")
        case .insertLineBelow: insertLineBelow()
        case .insertTab: insertText("\t")
        case .indentOrInsertTab: if hasSelection { indentSelection() } else { insertText("\t") }
        case .indent: indentSelection()
        case .outdent: outdentSelection()
        case .deleteBackward: deleteBackward()
        case .deleteForward: deleteForward()
        case .deleteBackwardByWord: deleteByWord(-1)
        case .deleteForwardByWord: deleteByWord(+1)
        case .deleteToLineStart: deleteToLineStart(isRepeat: isRepeat)
        case .deleteLine: deleteLines()
        case .findNext: findNext()
        case .findPrevious: findPrevious()
        case .addCursorAbove: addCursors(rowDelta: -1)
        case .addCursorBelow: addCursors(rowDelta: +1)
        case .collapseCursors: collapseCursors()
        }
    }

    // MARK: - Keyboard

    /// Deliberately skips `interpretKeyEvents` / `NSTextInputClient`: each event
    /// is looked up in the key-binding table and dispatched as an
    /// `EditorCommand`, and unbound events insert their raw scalars. The trade
    /// is that IME and dead-key composition are not implemented.
    override func keyDown(with event: NSEvent) {
        if let cmd = keyBindings.command(for: event) {
            // With one cursor there is nothing for Escape to collapse, and the
            // key belongs to whatever is up the responder chain instead.
            if cmd == .collapseCursors && !selections.isMultiple {
                super.keyDown(with: event)
                return
            }
            execute(cmd, isRepeat: event.isARepeat)
            return
        }
        if tryInsertPrintable(event) { return }
        // Unhandled: forward up the chain (⌘S for menu, escape, etc.).
        super.keyDown(with: event)
    }

    private func tryInsertPrintable(_ event: NSEvent) -> Bool {
        guard let chars = event.characters, let first = chars.unicodeScalars.first else {
            return false
        }
        let v = first.value
        let isAllowedControl = (v == 0x0A || v == 0x0D || v == 0x09)
        let isPrintable = v >= 0x20 && v != 0x7F
        if !(isAllowedControl || isPrintable) { return false }
        // AppKit reports arrow / function / page keys as code points in the
        // Apple private-use range. We never want to insert those literally.
        if (0xF700...0xF8FF).contains(v) { return false }
        let mods = event.modifierFlags.intersection([.command, .control])
        if !mods.isEmpty { return false }
        insertText(chars)
        return true
    }

    // MARK: - Mouse

    private enum DragGranularity { case character, word, line }
    private var dragGranularity: DragGranularity = .character
    private var dragAnchorRange = NSRange(location: 0, length: 0)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        endTypingGroup()
        let pt = convert(event.locationInWindow, from: nil)
        let (idx, aff) = charIndexAndAffinity(at: pt)

        if event.modifierFlags.contains(.shift) {
            setCaret(idx, extending: true, affinity: aff)
            dragGranularity = .character
            return
        }

        switch event.clickCount {
        case 2:
            let r = wordRange(in: storage, at: idx)
            dragGranularity = .word
            dragAnchorRange = r
            setSelection(r)
        case 3:
            let r = logicalLineRange(at: idx)
            dragGranularity = .line
            dragAnchorRange = r
            setSelection(r)
        default:
            dragGranularity = .character
            dragAnchorRange = NSRange(location: idx, length: 0)
            setCaret(idx, affinity: aff)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let (idx, aff) = charIndexAndAffinity(at: pt)
        switch dragGranularity {
        case .character: setCaret(idx, extending: true, affinity: aff)
        case .word: extendSelectionToCover(unit: wordRange(in: storage, at: idx))
        case .line: extendSelectionToCover(unit: logicalLineRange(at: idx))
        }
    }

    private func extendSelectionToCover(unit: NSRange) {
        let aStart = dragAnchorRange.location
        let aEnd = dragAnchorRange.location + dragAnchorRange.length
        let uStart = unit.location
        let uEnd = unit.location + unit.length
        var extended = primary
        if uEnd < aStart {
            extended.anchor = aEnd
            extended.head = uStart
        } else if uStart > aEnd {
            extended.anchor = aStart
            extended.head = uEnd
        } else {
            extended.anchor = min(aStart, uStart)
            extended.head = max(aEnd, uEnd)
        }
        extended.affinity = .downstream
        extended.preferredX = nil
        selections = SelectionSet(extended)
        afterSelectionChange()
    }

    /// The full logical line (paragraph) containing `index`, bounded by `\n`/`\r`.
    /// Matches TextEdit's triple-click: the whole logical line is selected even
    /// when it soft-wraps across several visual lines. The trailing newline is
    /// included, consistent with a hard row's range.
    private func logicalLineRange(at index: Int) -> NSRange {
        storage.lineRange(storage.lineIndex(containing: index))
    }

    private func charIndexAndAffinity(at point: CGPoint) -> (Int, Affinity) {
        guard engine.visualLineCount > 0 else { return (0, .downstream) }
        let row = engine.visualLine(at: engine.visualIndex(forY: point.y))
        let position = engine.charIndex(atX: point.x - horizontalPadding, inRow: row)
        let contentEnd = row.contentRange.location + row.contentRange.length
        let affinity: Affinity =
            (row.endsInSoftWrap && position == contentEnd) ? .upstream : .downstream
        return (position, affinity)
    }

    // MARK: - Drag and drop

    /// Caret shown at the would-be drop point while a file drag hovers. It can't
    /// be the real `caretLayer`, which is hidden unless this view is the key
    /// window's first responder — neither is true of a window being dragged onto.
    private lazy var dropCaretLayer: CALayer = {
        let l = CALayer()
        l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        l.isHidden = true
        layer?.addSublayer(l)
        return l
    }()

    private static let fileURLReadingOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true
    ]

    /// The text a drop of `pasteboard` inserts: absolute POSIX paths in
    /// pasteboard order, one per line, unquoted and unescaped. Nothing is
    /// escaped because the paths are text in a text file, not shell input.
    /// Returns nil if the pasteboard carries no file URLs, which is how a
    /// plain-string drag gets rejected — this view never accepts one.
    static func droppedPathText(from pasteboard: NSPasteboard) -> String? {
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: fileURLReadingOptions
        )
        guard let urls = objects as? [URL], !urls.isEmpty else { return nil }
        return urls.map(\.path).joined(separator: "\n")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrag(sender) else {
            hideDropCaret()
            return []
        }
        let (index, affinity) = charIndexAndAffinity(at: dropPoint(sender))
        showDropCaret(at: index, affinity: affinity)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { hideDropCaret() }

    override func draggingEnded(_ sender: NSDraggingInfo) { hideDropCaret() }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsDrag(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hideDropCaret()
        guard let text = Self.droppedPathText(from: sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self)
        insertDroppedText(text, at: charIndexAndAffinity(at: dropPoint(sender)).0)
        return true
    }

    /// Insert `text` at `index` as a single undo step, leaving the caret after it.
    func insertDroppedText(_ text: String, at index: Int) {
        endTypingGroup()
        let at = max(0, min(textLength, index))
        replaceCharacters(in: NSRange(location: at, length: 0), with: text)
    }

    private func acceptsDrag(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: Self.fileURLReadingOptions
        )
    }

    private func dropPoint(_ sender: NSDraggingInfo) -> CGPoint {
        convert(sender.draggingLocation, from: nil)
    }

    private func showDropCaret(at index: Int, affinity: Affinity) {
        guard let rect = caretRect(atCharIndex: index, affinity: affinity) else {
            hideDropCaret()
            return
        }
        dropCaretLayer.backgroundColor = caretColorForCurrentAppearance()
        dropCaretLayer.frame = rect
        dropCaretLayer.isHidden = false
    }

    private func hideDropCaret() { dropCaretLayer.isHidden = true }

    /// Where the drop caret is currently drawn, or nil when no drag is hovering.
    var dropCaretRect: CGRect? { dropCaretLayer.isHidden ? nil : dropCaretLayer.frame }

    // MARK: - First responder

    override func becomeFirstResponder() -> Bool {
        resetBlink()
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        endTypingGroup()
        updateCaret()
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didResignKeyNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil
        )
        if let w = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowKeyChanged(_:)),
                name: NSWindow.didBecomeKeyNotification,
                object: w
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowKeyChanged(_:)),
                name: NSWindow.didResignKeyNotification,
                object: w
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowOcclusionChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: w
            )
        }
        updateCaret()
    }

    @objc private func windowKeyChanged(_ note: Notification) { updateCaret() }

    /// Repaints when the window becomes visible again, after being covered by
    /// another window, sent to another Space, or shown in Mission Control.
    ///
    /// Nothing is marked dirty on the way back, so anything the window server
    /// dropped while nobody could see the window would stay blank until an
    /// unrelated edit invalidated it. The caret comes back with its animation
    /// detached for the same reason. One viewport repaint covers both.
    @objc private func windowOcclusionChanged(_ note: Notification) {
        guard window?.occlusionState.contains(.visible) == true else { return }
        needsDisplay = true
        updateCaret()
    }

    // MARK: - Loading

    func loadText(_ newText: String) {
        endTypingGroup()
        storage.replaceAll(with: newText)
        engine.reloaded()
        selections = SelectionSet(.zero)
        undoManager?.removeAllActions(withTarget: self)
        searchMatches = []
        currentMatchIndex = nil
        layoutDidChange()
    }

    // MARK: - Standard edit actions

    @objc func copy(_ sender: Any?) {
        guard hasSelection else { return }
        let pb = NSPasteboard.general
        pb.declareTypes([.string], owner: nil)
        pb.setString(selectedText, forType: .string)
    }
    @objc func cut(_ sender: Any?) {
        copy(sender)
        guard hasSelection else { return }
        editEachCursor { TextEdit(range: $0.range, replacement: "") }
    }
    @objc func paste(_ sender: Any?) {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        pasteText(str)
    }

    /// Inserts clipboard text at every cursor. Split out from `paste(_:)` so the
    /// distribution rule can be exercised without the shared pasteboard.
    func pasteText(_ str: String) {
        let pieces = Self.pasteDistribution(of: str, across: selections.count)
        if !pieces.isEmpty {
            endTypingGroup()
            replaceCharacters(
                in: zip(selections.all, pieces).map {
                    TextEdit(range: $0.range, replacement: $1)
                },
                primary: selections.primaryIndex
            )
            return
        }
        insertText(str)
    }

    /// Splits pasted text into one piece per cursor, or gives back nothing when
    /// it should go in whole at every cursor instead.
    ///
    /// VSCode distributes a clipboard of exactly as many lines as there are
    /// cursors, one line each — which is what makes copying from N cursors and
    /// pasting back into N cursors round-trip. Anything else is inserted
    /// entire at every cursor. Text copied as whole lines ends in a terminator,
    /// and the empty piece after it is not a line of its own.
    static func pasteDistribution(of text: String, across cursorCount: Int) -> [String] {
        guard cursorCount > 1 else { return [] }
        var pieces = text.split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        )
        .map(String.init)
        if pieces.count == cursorCount + 1 && pieces.last?.isEmpty == true {
            pieces.removeLast()
        }
        return pieces.count == cursorCount ? pieces : []
    }
    override func selectAll(_ sender: Any?) {
        setSelection(NSRange(location: 0, length: textLength))
    }
    @objc func undo(_ sender: Any?) {
        endTypingGroup()
        undoManager?.undo()
    }
    @objc func redo(_ sender: Any?) {
        endTypingGroup()
        undoManager?.redo()
    }

    // MARK: - Font size

    /// Bounds for the Bigger/Smaller commands (⌘+ / ⌘-), matching the range a
    /// monospaced editor stays legible in.
    private let minFontSize: CGFloat = 4
    private let maxFontSize: CGFloat = 288

    /// Point-size change per Bigger/Smaller press.
    private let fontSizeStep: CGFloat = 2

    /// Point size ⌘0 goes back to. Captured just before the first Bigger/Smaller
    /// rather than at construction, so a caller that installs its own font gets
    /// that font's size as the baseline instead of the built-in default.
    private var defaultFontSize: CGFloat?

    /// Resize the editor font by `delta` points, clamped to `[minFontSize,
    /// maxFontSize]`. Setting `font` re-measures the document via its `didSet`.
    private func adjustFontSize(by delta: CGFloat) {
        let newSize = min(max(font.pointSize + delta, minFontSize), maxFontSize)
        guard newSize != font.pointSize else { return }
        if defaultFontSize == nil { defaultFontSize = font.pointSize }
        font = NSFont(descriptor: font.fontDescriptor, size: newSize) ?? font
    }

    @objc func makeTextBigger(_ sender: Any?) { adjustFontSize(by: fontSizeStep) }
    @objc func makeTextSmaller(_ sender: Any?) { adjustFontSize(by: -fontSizeStep) }
    @objc func resetFontSize(_ sender: Any?) {
        guard let baseline = defaultFontSize else { return }
        adjustFontSize(by: baseline - font.pointSize)
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return hasSelection
        case #selector(undo(_:)): return undoManager?.canUndo ?? false
        case #selector(redo(_:)): return undoManager?.canRedo ?? false
        case #selector(makeTextBigger(_:)): return font.pointSize < maxFontSize
        case #selector(makeTextSmaller(_:)): return font.pointSize > minFontSize
        case #selector(resetFontSize(_:)):
            return font.pointSize != (defaultFontSize ?? font.pointSize)
        default: return true
        }
    }
}

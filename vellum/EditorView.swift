import AppKit
import CoreText

final class EditorView: NSView, NSUserInterfaceValidations {

    // MARK: - State

    private let storage = TextStorage()
    private var selection: Selection = .zero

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
    var selectionRange: NSRange { selection.range }
    var hasSelection: Bool { !selection.isCaret }
    var caret: Int { selection.head }
    var caretAffinity: Affinity { selection.affinity }
    var textLength: Int { storage.length }

    /// The selected text. Cheaper than slicing `text`, which materialises the
    /// whole document.
    var selectedText: String { storage.substring(selection.range) }

    /// Rows the document occupies once soft wrapping is taken into account.
    var visualRowCount: Int { engine.visualLineCount }

    // MARK: - Caret

    /// Caret rendered as a sublayer so we can fade opacity on the compositor
    /// instead of toggling on/off in `draw(_:)`. Matches TextEdit's smooth
    /// pulse rather than a hard blink.
    private let caretLayer = CALayer()
    private static let caretAnimationKey = "caretPulse"
    private static let caretFadeDuration: CFTimeInterval = 1.06

    private func setupCaretLayer() {
        caretLayer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        caretLayer.isHidden = true
        caretLayer.backgroundColor = caretColorForCurrentAppearance()
        layer?.addSublayer(caretLayer)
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
        caretLayer.backgroundColor = caretColorForCurrentAppearance()
    }

    /// Re-position the caret layer and (re)start its pulse animation so the
    /// caret is fully visible immediately after motion / typing / focus change.
    private func updateCaret() {
        let visible =
            !hasSelection && window?.isKeyWindow == true && window?.firstResponder === self
        guard visible, let rect = caretRect else {
            caretLayer.isHidden = true
            caretLayer.removeAnimation(forKey: Self.caretAnimationKey)
            return
        }
        caretLayer.isHidden = false
        caretLayer.frame = rect
        startCaretAnimation()
    }

    private func startCaretAnimation() {
        caretLayer.removeAnimation(forKey: Self.caretAnimationKey)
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
        caretLayer.add(anim, forKey: Self.caretAnimationKey)
    }

    private func resetBlink() { updateCaret() }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // The document view is as tall as the whole document, which for a large
        // file is millions of points. Everything below is proportional to the
        // number of rows painted, so clamp to what's actually on screen first.
        let onscreen = visibleRect
        let paintRect = onscreen.isEmpty ? dirtyRect : dirtyRect.intersection(onscreen)
        guard !paintRect.isEmpty else { return }

        let rows = engine.visualRange(intersecting: paintRect)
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

        if hasSelection {
            let selColor: NSColor =
                (window?.isKeyWindow ?? false)
                ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
            selColor.setFill()
            for rect in rowRects(for: selection.range, rows: rows) { rect.fill() }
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

    private var caretRect: CGRect? {
        guard engine.visualLineCount > 0 else { return nil }
        let v = engine.visualIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let row = engine.visualLine(at: v)
        let contentEnd = row.contentRange.location + row.contentRange.length
        let x: CGFloat
        if selection.affinity == .upstream && selection.head == contentEnd {
            x = engine.width(ofRow: row)
        } else {
            x = engine.xOffset(ofCharIndex: selection.head, inRow: row)
        }
        return CGRect(x: horizontalPadding + x, y: row.topY, width: 2, height: row.height)
    }

    /// Fill rectangles for `range`, restricted to the rows being painted.
    private func rowRects(for range: NSRange, rows: Range<Int>) -> [CGRect] {
        guard range.length > 0 else { return [] }
        let start = range.location
        let end = range.location + range.length
        var rects: [CGRect] = []
        for v in rows {
            let row = engine.visualLine(at: v)
            let rowStart = row.range.location
            let rowEnd = row.range.location + row.range.length
            if rowEnd <= start || rowStart > end { continue }
            if row.range.length == 0 && rowStart == end { continue }
            let x1 = engine.xOffset(ofCharIndex: max(start, rowStart), inRow: row)
            var x2 = engine.xOffset(ofCharIndex: min(end, rowEnd), inRow: row)
            if end > rowEnd {
                // The selection continues past this row, so its trailing line break is
                // included. Match TextEdit and fill to the right edge of the text container
                // rather than hugging the text.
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
        let firstRow = engine.visualLine(at: rows.lowerBound)
        let lastRow = engine.visualLine(at: rows.upperBound - 1)
        let lo = firstRow.range.location
        let hi = lastRow.range.location + lastRow.range.length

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

    func replaceCharacters(in range: NSRange, with replacement: String, coalescable: Bool = false) {
        let clamped = clampedRange(range)
        let oldSubstring = storage.substring(clamped)

        if !coalescable { endTypingGroup() }

        let insertedLength = replacement.utf16.count

        if let undo = undoManager {
            let invertedRange = NSRange(location: clamped.location, length: insertedLength)
            let priorSelection = selection
            undo.registerUndo(withTarget: self) { target in
                target.replaceCharacters(in: invertedRange, with: oldSubstring)
                target.selection = priorSelection.clamped(to: target.textLength)
                target.needsDisplay = true
            }
            if oldSubstring.isEmpty {
                undo.setActionName("Typing")
            } else if replacement.isEmpty {
                undo.setActionName("Delete")
            } else {
                undo.setActionName("Replace")
            }
        }

        let result = storage.replace(clamped, with: replacement)
        engine.applyEdit(result)
        updateSearchMatches(replacing: clamped, withLength: insertedLength)

        selection = .caret(at: clamped.location + insertedLength)
        layoutDidChange()
        resetBlink()
        scrollCaretIntoView()
        onChange?()
    }

    private func clampedRange(_ range: NSRange) -> NSRange {
        let lo = max(0, min(storage.length, range.location))
        let hi = max(lo, min(storage.length, range.location + range.length))
        return NSRange(location: lo, length: hi - lo)
    }

    private func insertText(_ str: String) {
        let isSingleChar =
            !hasSelection && str.utf16.count == 1
            && str.unicodeScalars.first.map { $0.value >= 0x20 && $0.value != 0x09 } == true
        if isSingleChar {
            extendTypingGroup()
            replaceCharacters(
                in: NSRange(location: selection.head, length: 0),
                with: str,
                coalescable: true
            )
        } else {
            replaceCharacters(in: selection.range, with: str)
        }
    }

    private func deleteBackward() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        guard selection.head > 0 else { return }
        var start = selection.head - 1
        let c = storage.character(at: start)
        if (0xDC00...0xDFFF).contains(c) && start > 0 { start -= 1 }
        replaceCharacters(in: NSRange(location: start, length: selection.head - start), with: "")
    }

    private func deleteForward() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        guard selection.head < storage.length else { return }
        var len = 1
        let c = storage.character(at: selection.head)
        if (0xD800...0xDBFF).contains(c) && selection.head + 1 < storage.length { len = 2 }
        replaceCharacters(in: NSRange(location: selection.head, length: len), with: "")
    }

    private func deleteBackwardByWord() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        guard selection.head > 0 else { return }
        let boundary = wordBoundary(in: storage, from: selection.head, direction: -1)
        replaceCharacters(
            in: NSRange(location: boundary, length: selection.head - boundary),
            with: ""
        )
    }

    private func deleteForwardByWord() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        guard selection.head < textLength else { return }
        let boundary = wordBoundary(in: storage, from: selection.head, direction: +1)
        replaceCharacters(
            in: NSRange(location: selection.head, length: boundary - selection.head),
            with: ""
        )
    }

    private func deleteToLineStart() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        let v = engine.visualIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let rowStart = engine.visualLine(at: v).range.location
        guard rowStart < selection.head else { return }
        replaceCharacters(
            in: NSRange(location: rowStart, length: selection.head - rowStart),
            with: ""
        )
    }

    // MARK: - Typing coalescing

    private var typingGroupActive = false
    private var typingGroupTimer: Timer?
    private let typingGroupIdleTimeout: TimeInterval = 0.5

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

    private func endTypingGroup() {
        guard typingGroupActive else { return }
        typingGroupTimer?.invalidate()
        typingGroupTimer = nil
        undoManager?.endUndoGrouping()
        typingGroupActive = false
    }

    // MARK: - Caret movement

    func setSelection(_ range: NSRange, affinity: Affinity = .downstream) {
        endTypingGroup()
        let n = textLength
        selection.anchor = max(0, min(n, range.location))
        selection.head = max(0, min(n, range.location + range.length))
        selection.affinity = affinity
        selection.preferredX = nil
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    func setCaret(_ position: Int, extending: Bool = false, affinity: Affinity = .downstream) {
        endTypingGroup()
        let p = max(0, min(textLength, position))
        if extending {
            selection.head = p
        } else {
            selection.anchor = p
            selection.head = p
        }
        selection.affinity = affinity
        selection.preferredX = nil
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func moveHorizontal(_ delta: Int, extending: Bool) {
        if hasSelection && !extending {
            setCaret(delta > 0 ? selection.high : selection.low)
            return
        }
        // A soft-wrap boundary is two visual caret positions at one offset:
        // the end of the wrapped line (upstream) and the start of the next
        // (downstream). Arrowing across the boundary visits both — the caret
        // flips between them before it crosses a character — so left/right
        // sequences are exact inverses. Shift-extension skips the flip: every
        // press should change the selection.
        if !extending && engine.isSoftWrapBoundary(selection.head) {
            if delta < 0 && selection.affinity == .downstream {
                setCaret(selection.head, affinity: .upstream)
                return
            }
            if delta > 0 && selection.affinity == .upstream {
                setCaret(selection.head, affinity: .downstream)
                return
            }
        }
        var pos = selection.head + delta
        if pos > 0 && pos < storage.length {
            let c = storage.character(at: pos)
            if (0xDC00...0xDFFF).contains(c) { pos += (delta > 0 ? 1 : -1) }
        }
        // Arriving at the boundary stops at the near visual position first:
        // moving right, the end of the wrapped line; moving left, the start
        // of the next (setCaret's downstream default).
        let affinity: Affinity =
            (delta > 0 && engine.isSoftWrapBoundary(pos)) ? .upstream : .downstream
        setCaret(pos, extending: extending, affinity: affinity)
    }

    private func moveHorizontalByWord(_ delta: Int, extending: Bool) {
        if hasSelection && !extending {
            setCaret(delta > 0 ? selection.high : selection.low)
            return
        }
        let pos = wordBoundary(in: storage, from: selection.head, direction: delta)
        setCaret(pos, extending: extending)
    }

    private func moveVertical(_ delta: Int, extending: Bool) {
        moveToRow(offsetBy: delta, extending: extending)
    }

    private func movePage(_ delta: Int, extending: Bool) {
        let visibleHeight = enclosingScrollView?.contentView.bounds.height ?? bounds.height
        let pageRows = max(1, Int(visibleHeight / max(1, engine.lineHeight)))
        moveToRow(offsetBy: delta * pageRows, extending: extending)
    }

    /// Moves the caret `rowDelta` visual rows, keeping its column. Shared by the
    /// arrow keys and Page Up/Down, which differ only in how far they jump.
    private func moveToRow(offsetBy rowDelta: Int, extending: Bool) {
        let rowCount = engine.visualLineCount
        guard rowCount > 0 else { return }
        let v = engine.visualIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let row = engine.visualLine(at: v)
        let contentEnd = row.contentRange.location + row.contentRange.length
        let currentX: CGFloat
        if let px = selection.preferredX {
            currentX = px
        } else if selection.affinity == .upstream && selection.head == contentEnd {
            currentX = engine.width(ofRow: row)
        } else {
            currentX = engine.xOffset(ofCharIndex: selection.head, inRow: row)
        }

        let targetIndex = v + rowDelta
        var newPos: Int
        var newAffinity: Affinity = .downstream
        if targetIndex < 0 {
            newPos = 0
        } else if targetIndex >= rowCount {
            newPos = textLength
        } else {
            let target = engine.visualLine(at: targetIndex)
            newPos = engine.charIndex(atX: currentX, inRow: target)
            let targetContentEnd = target.contentRange.location + target.contentRange.length
            if target.endsInSoftWrap && newPos == targetContentEnd { newAffinity = .upstream }
        }

        if extending {
            selection.head = newPos
        } else {
            selection.anchor = newPos
            selection.head = newPos
        }
        selection.affinity = newAffinity
        selection.preferredX = currentX
        endTypingGroup()
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func moveToVisualLineStart(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        let v = engine.visualIndex(forCharIndex: selection.head, affinity: selection.affinity)
        setCaret(engine.visualLine(at: v).range.location, extending: extending)
    }

    private func moveToVisualLineEnd(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        let v = engine.visualIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let row = engine.visualLine(at: v)
        let contentEnd = row.contentRange.location + row.contentRange.length
        setCaret(
            contentEnd,
            extending: extending,
            affinity: row.endsInSoftWrap ? .upstream : .downstream
        )
    }

    private func moveToDocumentStart(extending: Bool) { setCaret(0, extending: extending) }
    private func moveToDocumentEnd(extending: Bool) { setCaret(textLength, extending: extending) }

    private func scrollCaretIntoView() {
        guard let rect = caretRect else { return }
        scrollToVisible(rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding))
    }

    // MARK: - Indent / outdent

    /// Logical lines any part of `range` sits on.
    private func touchedLineIndices(by range: NSRange) -> Range<Int> {
        let first = storage.lineIndex(containing: range.location)
        let last = storage.lineIndex(containing: range.location + range.length)
        return first..<(last + 1)
    }

    private func indentSelection() {
        guard hasSelection else {
            insertText("\t")
            return
        }
        let lines = touchedLineIndices(by: selection.range)
        var rewritten = ""
        var lineStarts: [Int] = []
        for line in lines {
            let r = storage.lineRange(line)
            lineStarts.append(r.location)
            rewritten += "\t"
            rewritten += storage.substring(r)
        }

        applySpanRewrite(lines: lines, rewritten: rewritten, actionName: "Indent") { position in
            var shift = 0
            for start in lineStarts where start < position { shift += 1 }
            return position + shift
        }
    }

    private func outdentSelection() {
        let lines = touchedLineIndices(by: selection.range)
        var removals: [(start: Int, length: Int)] = []
        for line in lines {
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

        var rewritten = ""
        for line in lines {
            let r = storage.lineRange(line)
            let drop = removals.first { $0.start == r.location }?.length ?? 0
            rewritten += storage.substring(
                NSRange(location: r.location + drop, length: r.length - drop)
            )
        }

        applySpanRewrite(lines: lines, rewritten: rewritten, actionName: "Outdent") { position in
            var shift = 0
            for removal in removals where removal.start < position {
                shift += min(removal.length, position - removal.start)
            }
            return max(0, position - shift)
        }
    }

    /// Rewrites a run of whole logical lines in one edit and maps the selection
    /// through it. Doing this as a single replacement rather than one per line
    /// keeps indenting a large selection proportional to the selection instead
    /// of to the selection times the document.
    private func applySpanRewrite(
        lines: Range<Int>,
        rewritten: String,
        actionName: String,
        mapPosition: (Int) -> Int
    ) {
        let spanStart = storage.lineStarts[lines.lowerBound]
        let lastRange = storage.lineRange(lines.upperBound - 1)
        let spanEnd = lastRange.location + lastRange.length

        let oldAnchor = selection.anchor
        let oldHead = selection.head

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        replaceCharacters(
            in: NSRange(location: spanStart, length: spanEnd - spanStart),
            with: rewritten
        )
        undoManager?.setActionName(actionName)
        undoManager?.endUndoGrouping()

        selection.anchor = max(0, min(textLength, mapPosition(oldAnchor)))
        selection.head = max(0, min(textLength, mapPosition(oldHead)))
        selection.affinity = .downstream
        selection.preferredX = nil
        needsDisplay = true
    }

    // MARK: - Search

    private(set) var searchQuery: String = ""
    private(set) var searchMatches: [NSRange] = []
    private(set) var currentMatchIndex: Int?
    var onSearchUpdate: (() -> Void)?

    func setSearch(query: String) {
        searchQuery = query
        recomputeSearchMatches()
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

    func execute(_ command: EditorCommand) {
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
        case .insertTab: insertText("\t")
        case .indentOrInsertTab: if hasSelection { indentSelection() } else { insertText("\t") }
        case .outdent: outdentSelection()
        case .deleteBackward: deleteBackward()
        case .deleteForward: deleteForward()
        case .deleteBackwardByWord: deleteBackwardByWord()
        case .deleteForwardByWord: deleteForwardByWord()
        case .deleteToLineStart: deleteToLineStart()
        case .findNext: findNext()
        case .findPrevious: findPrevious()
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if let cmd = keyBindings.command(for: event) {
            execute(cmd)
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
        if uEnd < aStart {
            selection.anchor = aEnd
            selection.head = uStart
        } else if uStart > aEnd {
            selection.anchor = aStart
            selection.head = uEnd
        } else {
            selection.anchor = min(aStart, uStart)
            selection.head = max(aEnd, uEnd)
        }
        selection.affinity = .downstream
        selection.preferredX = nil
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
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
        }
        updateCaret()
    }

    @objc private func windowKeyChanged(_ note: Notification) { updateCaret() }

    // MARK: - Loading

    func loadText(_ newText: String) {
        endTypingGroup()
        storage.replaceAll(with: newText)
        engine.reloaded()
        selection = .zero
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
        if hasSelection { replaceCharacters(in: selection.range, with: "") }
    }
    @objc func paste(_ sender: Any?) {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        insertText(str)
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

    /// Resize the editor font by `delta` points, clamped to `[minFontSize,
    /// maxFontSize]`. Setting `font` re-measures the document via its `didSet`.
    private func adjustFontSize(by delta: CGFloat) {
        let newSize = min(max(font.pointSize + delta, minFontSize), maxFontSize)
        guard newSize != font.pointSize else { return }
        font = NSFont(descriptor: font.fontDescriptor, size: newSize) ?? font
    }

    @objc func makeTextBigger(_ sender: Any?) { adjustFontSize(by: fontSizeStep) }
    @objc func makeTextSmaller(_ sender: Any?) { adjustFontSize(by: -fontSizeStep) }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return hasSelection
        case #selector(undo(_:)): return undoManager?.canUndo ?? false
        case #selector(redo(_:)): return undoManager?.canRedo ?? false
        case #selector(makeTextBigger(_:)): return font.pointSize < maxFontSize
        case #selector(makeTextSmaller(_:)): return font.pointSize > minFontSize
        default: return true
        }
    }
}

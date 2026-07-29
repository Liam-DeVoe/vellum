import AppKit
import CoreText

final class EditorView: NSView, NSUserInterfaceValidations {

    // MARK: - State

    private(set) var text: String = ""
    private var selection: Selection = .zero

    var font: NSFont =
        NSFont(name: "Monaco", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
    { didSet { invalidateLayout() } }

    /// Visual width of a `\t`, measured in space-character advances. A tab
    /// renders to the next multiple of this width (elastic tab stops).
    var tabWidthInSpaces: Int = 4 { didSet { invalidateLayout() } }

    /// Map from key chords to editor commands. Mutable so callers can rebind.
    var keyBindings = KeyBindings()

    let horizontalPadding: CGFloat = 5
    let verticalPadding: CGFloat = 0

    var onChange: (() -> Void)?

    // MARK: - Layout cache

    private var cachedLayout: TextLayout?
    private var cachedLayoutWidth: CGFloat = -1

    private var currentLayout: TextLayout {
        let width = max(1, bounds.width - 2 * horizontalPadding)
        if let l = cachedLayout, cachedLayoutWidth == width { return l }
        let l = layoutText(
            text,
            font: font,
            width: width,
            topInset: verticalPadding,
            bottomInset: verticalPadding,
            tabWidthInSpaces: tabWidthInSpaces
        )
        cachedLayout = l
        cachedLayoutWidth = width
        return l
    }

    private func invalidateLayout() {
        cachedLayout = nil
        cachedLayoutWidth = -1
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
        let needed = currentLayout.totalHeight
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
            cachedLayout = nil
            cachedLayoutWidth = -1
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
        syncFrameHeight()
    }

    // MARK: - Public selection accessors

    var selectionRange: NSRange { selection.range }
    var hasSelection: Bool { !selection.isCaret }
    var caret: Int { selection.head }
    var caretAffinity: Affinity { selection.affinity }
    var textLength: Int { (text as NSString).length }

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
        let lay = currentLayout

        if !searchMatches.isEmpty {
            for (i, r) in searchMatches.enumerated() {
                let color: NSColor =
                    (i == currentMatchIndex)
                    ? NSColor.systemOrange.withAlphaComponent(0.55)
                    : NSColor.systemYellow.withAlphaComponent(0.35)
                color.setFill()
                for rect in selectionRects(for: r, in: lay) { rect.fill() }
            }
        }

        if hasSelection {
            let selColor: NSColor =
                (window?.isKeyWindow ?? false)
                ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
            selColor.setFill()
            for rect in selectionRects(for: selection.range, in: lay) { rect.fill() }
        }

        ctx.saveGState()
        ctx.textMatrix = .identity
        for line in lay.lines {
            ctx.saveGState()
            ctx.translateBy(x: horizontalPadding, y: line.baselineY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line.line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        updateCaret()
    }

    private var caretRect: CGRect? {
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return nil }
        let idx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let line = lay.lines[idx]
        let lineEnd = line.range.location + line.range.length
        let x: CGFloat
        if selection.affinity == .upstream && selection.head == lineEnd {
            x = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
        } else {
            x = CTLineGetOffsetForStringIndex(line.line, selection.head, nil)
        }
        return CGRect(x: horizontalPadding + x, y: line.topY, width: 2, height: line.height)
    }

    private func selectionRects(for range: NSRange, in lay: TextLayout) -> [CGRect] {
        guard range.length > 0 else { return [] }
        let start = range.location
        let end = range.location + range.length
        var rects: [CGRect] = []
        for line in lay.lines {
            let lineStart = line.range.location
            let lineEnd = line.range.location + line.range.length
            if lineEnd <= start || lineStart > end { continue }
            if line.range.length == 0 && lineStart == end { continue }
            let segStart = max(start, lineStart)
            let segEnd = min(end, lineEnd)
            let x1 = CTLineGetOffsetForStringIndex(line.line, segStart, nil)
            var x2 = CTLineGetOffsetForStringIndex(line.line, segEnd, nil)
            if end > lineEnd {
                // The selection continues past this line, so its trailing line break is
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
                y: line.topY,
                width: x2 - x1,
                height: line.height
            )
            rects.append(backingAlignedRect(rect, options: .alignAllEdgesNearest))
        }
        return rects
    }

    // MARK: - Editing (with coalesced undo)

    func replaceCharacters(in range: NSRange, with replacement: String, coalescable: Bool = false) {
        let ns = text as NSString
        let oldSubstring = ns.substring(with: range)

        if !coalescable { endTypingGroup() }

        if let undo = undoManager {
            let invertedRange = NSRange(
                location: range.location,
                length: (replacement as NSString).length
            )
            let priorSelection = selection
            undo.registerUndo(withTarget: self) { target in
                target.replaceCharacters(in: invertedRange, with: oldSubstring)
                target.selection = priorSelection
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

        text = ns.replacingCharacters(in: range, with: replacement)
        let newCaret = range.location + (replacement as NSString).length
        selection = .caret(at: newCaret)
        invalidateLayout()
        invalidateSearchMatches()
        resetBlink()
        scrollCaretIntoView()
        onChange?()
    }

    private func insertText(_ str: String) {
        let isSingleChar =
            !hasSelection && (str as NSString).length == 1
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
        let ns = text as NSString
        var start = selection.head - 1
        let c = ns.character(at: start)
        if (0xDC00...0xDFFF).contains(c) && start > 0 { start -= 1 }
        replaceCharacters(in: NSRange(location: start, length: selection.head - start), with: "")
    }

    private func deleteForward() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        let ns = text as NSString
        guard selection.head < ns.length else { return }
        var len = 1
        let c = ns.character(at: selection.head)
        if (0xD800...0xDBFF).contains(c) && selection.head + 1 < ns.length { len = 2 }
        replaceCharacters(in: NSRange(location: selection.head, length: len), with: "")
    }

    private func deleteBackwardByWord() {
        endTypingGroup()
        if hasSelection {
            replaceCharacters(in: selection.range, with: "")
            return
        }
        guard selection.head > 0 else { return }
        let boundary = wordBoundary(in: text as NSString, from: selection.head, direction: -1)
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
        let boundary = wordBoundary(in: text as NSString, from: selection.head, direction: +1)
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
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return }
        let lineIdx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let lineStart = lay.lines[lineIdx].range.location
        guard lineStart < selection.head else { return }
        replaceCharacters(
            in: NSRange(location: lineStart, length: selection.head - lineStart),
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
        if !extending && isSoftWrapBoundary(selection.head) {
            if delta < 0 && selection.affinity == .downstream {
                setCaret(selection.head, affinity: .upstream)
                return
            }
            if delta > 0 && selection.affinity == .upstream {
                setCaret(selection.head, affinity: .downstream)
                return
            }
        }
        let ns = text as NSString
        var pos = selection.head + delta
        if pos > 0 && pos < ns.length {
            let c = ns.character(at: pos)
            if (0xDC00...0xDFFF).contains(c) { pos += (delta > 0 ? 1 : -1) }
        }
        // Arriving at the boundary stops at the near visual position first:
        // moving right, the end of the wrapped line; moving left, the start
        // of the next (setCaret's downstream default).
        let affinity: Affinity =
            (delta > 0 && isSoftWrapBoundary(pos)) ? .upstream : .downstream
        setCaret(pos, extending: extending, affinity: affinity)
    }

    /// True when `pos` is the start of a visual line that continues the
    /// previous one (a soft wrap, not a hard newline).
    private func isSoftWrapBoundary(_ pos: Int) -> Bool {
        let lay = currentLayout
        let idx = lay.lineIndex(forCharIndex: pos, affinity: .downstream)
        return idx > 0 && lay.lines[idx].range.location == pos
            && lay.lines[idx - 1].endsInSoftWrap
    }

    private func moveHorizontalByWord(_ delta: Int, extending: Bool) {
        if hasSelection && !extending {
            setCaret(delta > 0 ? selection.high : selection.low)
            return
        }
        let pos = wordBoundary(in: text as NSString, from: selection.head, direction: delta)
        setCaret(pos, extending: extending)
    }

    private func moveVertical(_ delta: Int, extending: Bool) {
        let lay = currentLayout
        let lineIdx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let line = lay.lines[lineIdx]
        let lineEnd = line.range.location + line.range.length
        let currentX: CGFloat
        if let px = selection.preferredX {
            currentX = px
        } else if selection.affinity == .upstream && selection.head == lineEnd {
            currentX = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
        } else {
            currentX = CTLineGetOffsetForStringIndex(line.line, selection.head, nil)
        }

        let targetIdx = lineIdx + delta
        var newPos: Int
        var newAffinity: Affinity = .downstream
        if targetIdx < 0 {
            newPos = 0
        } else if targetIdx >= lay.lines.count {
            newPos = textLength
        } else {
            let target = lay.lines[targetIdx]
            let raw = CTLineGetStringIndexForPosition(target.line, CGPoint(x: currentX, y: 0))
            if raw == kCFNotFound {
                newPos = target.range.location
            } else {
                let tLineEnd = target.range.location + target.range.length
                var p = max(target.range.location, min(tLineEnd, raw))
                let isLast = targetIdx == lay.lines.count - 1
                if !isLast && p == tLineEnd && target.range.length > 0 {
                    if target.endsInSoftWrap { newAffinity = .upstream } else { p -= 1 }
                }
                newPos = p
            }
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
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return }
        let lineIdx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        setCaret(lay.lines[lineIdx].range.location, extending: extending)
    }

    private func moveToVisualLineEnd(extending: Bool) {
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return }
        let lineIdx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let line = lay.lines[lineIdx]
        let lineEnd = line.range.location + line.range.length
        let isLast = lineIdx == lay.lines.count - 1
        var pos = lineEnd
        var aff: Affinity = .downstream
        if !isLast && line.range.length > 0 {
            if line.endsInSoftWrap { aff = .upstream } else { pos = lineEnd - 1 }
        }
        setCaret(pos, extending: extending, affinity: aff)
    }

    private func moveToDocumentStart(extending: Bool) { setCaret(0, extending: extending) }
    private func moveToDocumentEnd(extending: Bool) { setCaret(textLength, extending: extending) }

    private func movePage(_ delta: Int, extending: Bool) {
        let visibleHeight = enclosingScrollView?.contentView.bounds.height ?? bounds.height
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return }
        let pageLines = max(1, Int(visibleHeight / max(1, lay.lineHeight)))
        let lineIdx = lay.lineIndex(forCharIndex: selection.head, affinity: selection.affinity)
        let line = lay.lines[lineIdx]
        let currentX =
            selection.preferredX ?? CTLineGetOffsetForStringIndex(line.line, selection.head, nil)
        let targetIdx = max(0, min(lay.lines.count - 1, lineIdx + delta * pageLines))
        let target = lay.lines[targetIdx]
        let raw = CTLineGetStringIndexForPosition(target.line, CGPoint(x: currentX, y: 0))
        let tLineEnd = target.range.location + target.range.length
        var pos =
            (raw == kCFNotFound)
            ? target.range.location : max(target.range.location, min(tLineEnd, raw))
        let isLast = targetIdx == lay.lines.count - 1
        if !isLast && pos == tLineEnd && target.range.length > 0 {
            let lastChar = (text as NSString).character(at: tLineEnd - 1)
            if lastChar == 0x0A || lastChar == 0x0D { pos -= 1 }
        }
        if extending {
            selection.head = pos
        } else {
            selection.anchor = pos
            selection.head = pos
        }
        selection.affinity = .downstream
        selection.preferredX = currentX
        endTypingGroup()
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func scrollCaretIntoView() {
        guard let rect = caretRect else { return }
        scrollToVisible(rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding))
    }

    // MARK: - Indent / outdent

    private func indentSelection() {
        let ns = text as NSString
        guard hasSelection else {
            insertText("\t")
            return
        }
        let lineStarts = lineStartsTouched(by: selection.range, in: ns)
        let oldAnchor = selection.anchor
        let oldHead = selection.head

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        for start in lineStarts.reversed() {
            replaceCharacters(in: NSRange(location: start, length: 0), with: "\t")
        }
        undoManager?.setActionName("Indent")
        undoManager?.endUndoGrouping()

        func shift(_ p: Int) -> Int {
            var c = 0
            for s in lineStarts where s < p { c += 1 }
            return p + c
        }
        selection.anchor = shift(oldAnchor)
        selection.head = shift(oldHead)
        selection.affinity = .downstream
        selection.preferredX = nil
        needsDisplay = true
    }

    private func outdentSelection() {
        let ns = text as NSString
        let lineStarts: [Int]
        if hasSelection {
            lineStarts = lineStartsTouched(by: selection.range, in: ns)
        } else {
            lineStarts = lineStartsTouched(by: NSRange(location: selection.head, length: 0), in: ns)
        }
        var removals: [(start: Int, len: Int)] = []
        for start in lineStarts {
            guard start < ns.length else { continue }
            let c = ns.character(at: start)
            var len = 0
            if c == 0x09 {
                len = 1
            } else if c == 0x20 {
                while len < 4 && start + len < ns.length && ns.character(at: start + len) == 0x20 {
                    len += 1
                }
            }
            if len > 0 { removals.append((start, len)) }
        }
        guard !removals.isEmpty else { return }

        let oldAnchor = selection.anchor
        let oldHead = selection.head

        endTypingGroup()
        undoManager?.beginUndoGrouping()
        for r in removals.reversed() {
            replaceCharacters(in: NSRange(location: r.start, length: r.len), with: "")
        }
        undoManager?.setActionName("Outdent")
        undoManager?.endUndoGrouping()

        func shift(_ p: Int) -> Int {
            var s = p
            for r in removals where r.start < p { s -= min(r.len, p - r.start) }
            return max(0, s)
        }
        selection.anchor = shift(oldAnchor)
        selection.head = shift(oldHead)
        selection.affinity = .downstream
        selection.preferredX = nil
        needsDisplay = true
    }

    private func lineStartsTouched(by range: NSRange, in ns: NSString) -> [Int] {
        let length = ns.length
        let end = max(range.location, range.location + range.length)
        var i = range.location
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 0x0A || c == 0x0D { break }
            i -= 1
        }
        var starts: [Int] = [i]
        var p = i
        while p < length {
            let c = ns.character(at: p)
            p += 1
            if c == 0x0A || c == 0x0D {
                if p > end { break }
                if c == 0x0D && p < length && ns.character(at: p) == 0x0A { p += 1 }
                if p <= length { starts.append(p) }
            }
        }
        return starts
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
        recomputeSearchMatches()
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
        guard !searchMatches.isEmpty else { return }
        let ranges = searchMatches
        endTypingGroup()
        undoManager?.beginUndoGrouping()
        for r in ranges.reversed() { replaceCharacters(in: r, with: replacement) }
        undoManager?.setActionName("Replace All")
        undoManager?.endUndoGrouping()
        searchMatches = []
        currentMatchIndex = nil
        onSearchUpdate?()
    }

    private func recomputeSearchMatches() {
        guard !searchQuery.isEmpty else {
            searchMatches = []
            currentMatchIndex = nil
            return
        }
        var matches: [NSRange] = []
        let ns = text as NSString
        var loc = 0
        let options: NSString.CompareOptions = [.caseInsensitive]
        while loc < ns.length {
            let r = ns.range(
                of: searchQuery,
                options: options,
                range: NSRange(location: loc, length: ns.length - loc)
            )
            if r.location == NSNotFound { break }
            matches.append(r)
            loc = r.location + max(1, r.length)
        }
        searchMatches = matches
        if let idx = currentMatchIndex, idx >= matches.count {
            currentMatchIndex = matches.isEmpty ? nil : matches.count - 1
        }
    }

    private func invalidateSearchMatches() {
        if !searchQuery.isEmpty {
            recomputeSearchMatches()
            onSearchUpdate?()
        }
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
            let r = wordRange(in: text as NSString, at: idx)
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
        case .word: extendSelectionToCover(unit: wordRange(in: text as NSString, at: idx))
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
    /// included, consistent with a hard `LayoutLine.range`.
    private func logicalLineRange(at index: Int) -> NSRange {
        let ns = text as NSString
        let length = ns.length
        var start = min(index, length)
        while start > 0 {
            let c = ns.character(at: start - 1)
            if c == 0x0A || c == 0x0D { break }
            start -= 1
        }
        var end = min(index, length)
        while end < length {
            let c = ns.character(at: end)
            end += 1
            if c == 0x0A || c == 0x0D {
                if c == 0x0D && end < length && ns.character(at: end) == 0x0A { end += 1 }
                break
            }
        }
        return NSRange(location: start, length: end - start)
    }

    private func charIndexAndAffinity(at point: CGPoint) -> (Int, Affinity) {
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return (0, .downstream) }
        let lineIdx = lay.lineIndex(forY: point.y)
        let line = lay.lines[lineIdx]
        let lineEnd = line.range.location + line.range.length
        let xInLine = point.x - horizontalPadding
        let raw = CTLineGetStringIndexForPosition(line.line, CGPoint(x: xInLine, y: 0))
        var p = raw == kCFNotFound ? lineEnd : max(line.range.location, min(lineEnd, raw))
        var aff: Affinity = .downstream
        let isLast = lineIdx == lay.lines.count - 1
        if !isLast && p == lineEnd && line.range.length > 0 {
            if line.endsInSoftWrap { aff = .upstream } else { p -= 1 }
        }
        return (p, aff)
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
        text = newText
        selection = .zero
        undoManager?.removeAllActions(withTarget: self)
        searchMatches = []
        currentMatchIndex = nil
        invalidateLayout()
    }

    // MARK: - Standard edit actions

    @objc func copy(_ sender: Any?) {
        guard hasSelection else { return }
        let str = (text as NSString).substring(with: selection.range)
        let pb = NSPasteboard.general
        pb.declareTypes([.string], owner: nil)
        pb.setString(str, forType: .string)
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
    /// maxFontSize]`. Setting `font` invalidates the layout via its `didSet`.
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

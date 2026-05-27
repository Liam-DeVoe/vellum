import AppKit
import CoreText

final class EditorView: NSView, NSUserInterfaceValidations {

    // MARK: - State

    private(set) var text: String = ""

    /// UTF-16 offset where the selection began. When `anchor == head`, the
    /// selection is collapsed and this is the caret position.
    private(set) var anchor: Int = 0
    private(set) var head: Int = 0

    /// X-position preserved across vertical caret movement so up/down/up
    /// returns to the original column.
    private var preferredX: CGFloat?

    var font: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular) {
        didSet { invalidateLayout() }
    }

    let horizontalPadding: CGFloat = 8
    let verticalPadding: CGFloat = 8

    /// Fired whenever the text mutates. Window controller uses this to flip
    /// the dirty flag.
    var onChange: (() -> Void)?

    // MARK: - Layout cache

    private var cachedLayout: TextLayout?
    private var cachedLayoutWidth: CGFloat = -1

    private var currentLayout: TextLayout {
        let width = max(1, bounds.width - 2 * horizontalPadding)
        if let l = cachedLayout, cachedLayoutWidth == width {
            return l
        }
        let l = layoutText(
            text,
            font: font,
            width: width,
            topInset: verticalPadding,
            bottomInset: verticalPadding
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

    /// Resize our own frame so it matches the laid-out content height. This
    /// is what gives NSScrollView the right document size for scrolling.
    private func syncFrameHeight() {
        let needed = currentLayout.totalHeight
        if abs(frame.height - needed) > 0.5 {
            super.setFrameSize(NSSize(width: frame.width, height: needed))
        }
    }

    override var intrinsicContentSize: NSSize {
        return NSSize(width: NSView.noIntrinsicMetric, height: currentLayout.totalHeight)
    }

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        startCursorBlink()
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { cursorBlinkTimer?.invalidate() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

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

    // MARK: - Selection accessors

    var selectionRange: NSRange {
        let lo = min(anchor, head)
        return NSRange(location: lo, length: abs(anchor - head))
    }
    var hasSelection: Bool { anchor != head }
    var caret: Int { head }
    var textLength: Int { (text as NSString).length }

    // MARK: - Cursor blink

    private var cursorBlinkTimer: Timer?
    private var cursorOn: Bool = true

    private func startCursorBlink() {
        cursorBlinkTimer?.invalidate()
        cursorOn = true
        cursorBlinkTimer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.cursorOn.toggle()
            if let r = self.caretRect { self.setNeedsDisplay(r.insetBy(dx: -1, dy: -1)) }
        }
        // Keep the timer firing while the user is dragging / scrolling.
        RunLoop.current.add(cursorBlinkTimer!, forMode: .common)
    }
    private func resetBlink() {
        cursorOn = true
        startCursorBlink()
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let lay = currentLayout

        // Selection highlight.
        if hasSelection {
            let selColor: NSColor = (window?.isKeyWindow ?? false)
                ? .selectedTextBackgroundColor
                : .unemphasizedSelectedTextBackgroundColor
            selColor.setFill()
            for rect in selectionRects(for: selectionRange, in: lay) {
                rect.fill()
            }
        }

        // Text glyphs.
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

        // Caret.
        if !hasSelection,
           cursorOn,
           window?.isKeyWindow == true,
           window?.firstResponder === self,
           let rect = caretRect {
            NSColor.textColor.setFill()
            rect.fill()
        }
    }

    private var caretRect: CGRect? {
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return nil }
        let idx = lay.lineIndex(forCharIndex: caret)
        let line = lay.lines[idx]
        let x = CTLineGetOffsetForStringIndex(line.line, caret, nil)
        return CGRect(
            x: horizontalPadding + x,
            y: line.topY,
            width: 2,
            height: line.height
        )
    }

    private func selectionRects(for range: NSRange, in lay: TextLayout) -> [CGRect] {
        guard range.length > 0 else { return [] }
        let start = range.location
        let end = range.location + range.length
        var rects: [CGRect] = []
        for line in lay.lines {
            let lineStart = line.range.location
            let lineEnd = line.range.location + line.range.length
            if lineEnd < start || lineStart > end { continue }
            let segStart = max(start, lineStart)
            let segEnd = min(end, lineEnd)
            let x1 = CTLineGetOffsetForStringIndex(line.line, segStart, nil)
            var x2 = CTLineGetOffsetForStringIndex(line.line, segEnd, nil)
            // Selection that crosses a newline: visually extend to right edge.
            if end > lineEnd {
                let lineWidth = CGFloat(CTLineGetTypographicBounds(line.line, nil, nil, nil))
                x2 = max(x2, lineWidth) + font.pointSize * 0.4
            }
            if x2 <= x1 { continue }
            rects.append(CGRect(
                x: horizontalPadding + x1,
                y: line.topY,
                width: x2 - x1,
                height: line.height
            ))
        }
        return rects
    }

    // MARK: - Editing (with undo)

    func replaceCharacters(in range: NSRange, with replacement: String) {
        let ns = text as NSString
        let oldRange = range
        let oldSubstring = ns.substring(with: range)

        if let undo = undoManager {
            let invertedRange = NSRange(location: range.location, length: (replacement as NSString).length)
            let priorAnchor = anchor
            let priorHead = head
            undo.registerUndo(withTarget: self) { target in
                target.replaceCharacters(in: invertedRange, with: oldSubstring)
                target.anchor = priorAnchor
                target.head = priorHead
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
        anchor = newCaret
        head = newCaret
        preferredX = nil
        invalidateLayout()
        resetBlink()
        scrollCaretIntoView()
        onChange?()
        _ = oldRange  // captured by undo closure above
    }

    private func insertText(_ str: String) {
        replaceCharacters(in: selectionRange, with: str)
    }

    private func deleteBackward() {
        if hasSelection {
            replaceCharacters(in: selectionRange, with: "")
            return
        }
        guard caret > 0 else { return }
        let ns = text as NSString
        var start = caret - 1
        let c = ns.character(at: start)
        if (0xDC00...0xDFFF).contains(c) && start > 0 { start -= 1 }
        replaceCharacters(in: NSRange(location: start, length: caret - start), with: "")
    }

    private func deleteForward() {
        if hasSelection {
            replaceCharacters(in: selectionRange, with: "")
            return
        }
        let ns = text as NSString
        guard caret < ns.length else { return }
        var len = 1
        let c = ns.character(at: caret)
        if (0xD800...0xDBFF).contains(c) && caret + 1 < ns.length { len = 2 }
        replaceCharacters(in: NSRange(location: caret, length: len), with: "")
    }

    // MARK: - Caret movement

    func setSelection(_ range: NSRange) {
        let n = textLength
        let lo = max(0, min(n, range.location))
        let hi = max(0, min(n, range.location + range.length))
        anchor = lo
        head = hi
        preferredX = nil
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    func setCaret(_ position: Int, extending: Bool = false) {
        let n = textLength
        let p = max(0, min(n, position))
        if extending { head = p } else { anchor = p; head = p }
        preferredX = nil
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func moveHorizontal(_ delta: Int, extending: Bool) {
        let ns = text as NSString
        if hasSelection && !extending {
            let sel = selectionRange
            setCaret(delta > 0 ? sel.location + sel.length : sel.location)
            return
        }
        var pos = head + delta
        if pos > 0 && pos < ns.length {
            let c = ns.character(at: pos)
            if (0xDC00...0xDFFF).contains(c) {
                pos += (delta > 0 ? 1 : -1)
            }
        }
        setCaret(pos, extending: extending)
    }

    private func moveVertical(_ delta: Int, extending: Bool) {
        let lay = currentLayout
        let lineIdx = lay.lineIndex(forCharIndex: head)
        let line = lay.lines[lineIdx]
        let currentX = preferredX ?? CTLineGetOffsetForStringIndex(line.line, head, nil)

        let targetIdx = lineIdx + delta
        let newPos: Int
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
                let lineEnd = target.range.location + target.range.length
                var p = max(target.range.location, min(lineEnd, raw))
                // Don't land past a trailing newline.
                let isLast = targetIdx == lay.lines.count - 1
                if !isLast && p == lineEnd && target.range.length > 0 {
                    let lastChar = (text as NSString).character(at: lineEnd - 1)
                    if lastChar == 0x0A || lastChar == 0x0D { p -= 1 }
                }
                newPos = p
            }
        }

        if extending { head = newPos } else { anchor = newPos; head = newPos }
        preferredX = currentX
        resetBlink()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func scrollCaretIntoView() {
        guard let rect = caretRect else { return }
        scrollToVisible(rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding))
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])

        // Let menu shortcuts (⌘…) fall through to the responder chain.
        if modifiers.contains(.command) {
            super.keyDown(with: event)
            return
        }

        if let special = event.specialKey {
            switch special {
            case .leftArrow:  moveHorizontal(-1, extending: modifiers.contains(.shift)); return
            case .rightArrow: moveHorizontal( 1, extending: modifiers.contains(.shift)); return
            case .upArrow:    moveVertical(-1, extending: modifiers.contains(.shift)); return
            case .downArrow:  moveVertical( 1, extending: modifiers.contains(.shift)); return
            case .tab, .backTab: insertText("\t"); return
            case .carriageReturn, .enter: insertText("\n"); return
            case .delete: deleteForward(); return
            default: break
            }
        }

        guard let chars = event.characters, let first = chars.unicodeScalars.first else { return }
        switch first.value {
        case 0x7F: deleteBackward(); return         // Backspace
        case 0x0A, 0x0D: insertText("\n"); return   // Return / Enter
        case 0x09: insertText("\t"); return         // Tab
        case 0x1B: return                            // Escape — ignore for now
        default: break
        }

        // Plain printable input. We don't run IME, so this is just whatever
        // characters the OS produced from the keystroke.
        if !modifiers.contains(.control) {
            if chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) {
                insertText(chars)
            }
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let idx = charIndex(at: pt)
        if event.modifierFlags.contains(.shift) {
            setCaret(idx, extending: true)
        } else {
            setCaret(idx)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        setCaret(charIndex(at: pt), extending: true)
    }

    private func charIndex(at point: CGPoint) -> Int {
        let lay = currentLayout
        guard !lay.lines.isEmpty else { return 0 }
        let lineIdx = lay.lineIndex(forY: point.y)
        let line = lay.lines[lineIdx]
        let xInLine = point.x - horizontalPadding
        let raw = CTLineGetStringIndexForPosition(line.line, CGPoint(x: xInLine, y: 0))
        if raw == kCFNotFound {
            return line.range.location + line.range.length
        }
        let lineEnd = line.range.location + line.range.length
        var p = max(line.range.location, min(lineEnd, raw))
        let isLast = lineIdx == lay.lines.count - 1
        if !isLast && p == lineEnd && line.range.length > 0 {
            let lastChar = (text as NSString).character(at: lineEnd - 1)
            if lastChar == 0x0A || lastChar == 0x0D { p -= 1 }
        }
        return p
    }

    // MARK: - First responder

    override func becomeFirstResponder() -> Bool {
        resetBlink()
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    // MARK: - Loading from disk

    func loadText(_ newText: String) {
        text = newText
        anchor = 0
        head = 0
        preferredX = nil
        undoManager?.removeAllActions(withTarget: self)
        invalidateLayout()
    }

    // MARK: - Standard edit actions (routed via responder chain)

    @objc func copy(_ sender: Any?) {
        guard hasSelection else { return }
        let str = (text as NSString).substring(with: selectionRange)
        let pb = NSPasteboard.general
        pb.declareTypes([.string], owner: nil)
        pb.setString(str, forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        copy(sender)
        if hasSelection { replaceCharacters(in: selectionRange, with: "") }
    }

    @objc func paste(_ sender: Any?) {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        insertText(str)
    }

    override func selectAll(_ sender: Any?) {
        setSelection(NSRange(location: 0, length: textLength))
    }

    @objc func undo(_ sender: Any?) { undoManager?.undo() }
    @objc func redo(_ sender: Any?) { undoManager?.redo() }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)):
            return hasSelection
        case #selector(undo(_:)):
            return undoManager?.canUndo ?? false
        case #selector(redo(_:)):
            return undoManager?.canRedo ?? false
        default:
            return true
        }
    }
}
